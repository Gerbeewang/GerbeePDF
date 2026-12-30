// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace GerbeePDF.Core;

/// <summary>随机访问字节源接口（内存 byte[] 与超大文件 FileStream 统一抽象，支持 64 位偏移）。</summary>
internal interface IPdfByteSource : IDisposable
{
    long Length { get; }
    bool IsFileBacked { get; }
    byte ReadByte(long offset);
    byte[] ReadBytes(long offset, long length);
    void CopyRangeTo(long offset, long length, Stream destination);
    long FindLastOccurrence(byte[] needle, long maxScanBytes);
}

internal sealed class ArrayByteSource : IPdfByteSource
{
    public byte[] Data { get; }
    public long Length => Data.Length;
    public bool IsFileBacked => false;

    public ArrayByteSource(byte[] data) => Data = data;

    public byte ReadByte(long offset) => Data[offset];

    public byte[] ReadBytes(long offset, long length)
    {
        var s = Math.Clamp(offset, 0L, Data.Length);
        var len = Math.Clamp(length, 0L, Data.Length - s);
        if (len == 0) return Array.Empty<byte>();
        var outArr = new byte[(int)len];
        Buffer.BlockCopy(Data, (int)s, outArr, 0, (int)len);
        return outArr;
    }

    public void CopyRangeTo(long offset, long length, Stream destination)
    {
        var s = Math.Clamp(offset, 0L, Data.Length);
        var len = Math.Clamp(length, 0L, Data.Length - s);
        if (len > 0) destination.Write(Data, (int)s, (int)len);
    }

    public long FindLastOccurrence(byte[] needle, long maxScanBytes)
    {
        if (needle.Length == 0 || Data.Length < needle.Length) return -1;
        var minIdx = maxScanBytes > 0 ? Math.Max(0, Data.Length - (int)Math.Min(Data.Length, maxScanBytes)) : 0;
        for (int i = Data.Length - needle.Length; i >= minIdx; i--)
        {
            if (Data[i] != needle[0]) continue;
            var ok = true;
            for (int j = 1; j < needle.Length; j++) if (Data[i + j] != needle[j]) { ok = false; break; }
            if (ok) return i;
        }
        return -1;
    }

    public void Dispose() { }
}

internal sealed class FileByteSource : IPdfByteSource
{
    private const int WindowSize = 128 * 1024;
    private const int CopyBufferSize = 4 * 1024 * 1024;

    private readonly FileStream _stream;
    private readonly object _lock = new();
    private readonly byte[] _window = new byte[WindowSize];
    private long _windowStart = -1;
    private int _windowCount;

    public string FilePath { get; }
    public long Length { get; }
    public bool IsFileBacked => true;

    public FileByteSource(string filePath)
    {
        FilePath = filePath;
        _stream = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 65536);
        Length = _stream.Length;
    }

    public byte ReadByte(long offset)
    {
        if (offset < 0 || offset >= Length) return 0;
        lock (_lock)
        {
            if (_windowStart >= 0 && offset >= _windowStart && offset < _windowStart + _windowCount)
                return _window[offset - _windowStart];
            var aligned = Math.Max(0, offset - 4096);
            _stream.Position = aligned;
            var toRead = (int)Math.Min(WindowSize, Length - aligned);
            var got = 0;
            while (got < toRead)
            {
                var n = _stream.Read(_window, got, toRead - got);
                if (n <= 0) break;
                got += n;
            }
            _windowStart = aligned;
            _windowCount = got;
            var idx = offset - aligned;
            return idx >= 0 && idx < got ? _window[idx] : (byte)0;
        }
    }

    public byte[] ReadBytes(long offset, long length)
    {
        if (length <= 0 || offset < 0 || offset >= Length) return Array.Empty<byte>();
        var toReadLong = Math.Min(length, Length - offset);
        if (toReadLong > Array.MaxLength)
            throw new IOException($"流对象体积过大（{toReadLong / 1024.0 / 1024.0:F1} MB），无法一次性读入内存字节数组。");
        var toRead = (int)toReadLong;
        lock (_lock)
        {
            if (_windowStart >= 0 && offset >= _windowStart && offset + toRead <= _windowStart + _windowCount)
            {
                var slice = new byte[toRead];
                Buffer.BlockCopy(_window, (int)(offset - _windowStart), slice, 0, toRead);
                return slice;
            }
            var buf = new byte[toRead];
            _stream.Position = offset;
            var got = 0;
            while (got < toRead)
            {
                var n = _stream.Read(buf, got, toRead - got);
                if (n <= 0) break;
                got += n;
            }
            if (got < toRead) Array.Resize(ref buf, got);
            return buf;
        }
    }

    public void CopyRangeTo(long offset, long length, Stream destination)
    {
        if (length <= 0 || offset < 0 || offset >= Length) return;
        var remaining = Math.Min(length, Length - offset);
        var buf = new byte[(int)Math.Min(remaining, CopyBufferSize)];
        var cur = offset;
        while (remaining > 0)
        {
            var want = (int)Math.Min(remaining, buf.Length);
            int got;
            lock (_lock)
            {
                _stream.Position = cur;
                got = _stream.Read(buf, 0, want);
            }
            if (got <= 0) break;
            destination.Write(buf, 0, got);
            cur += got;
            remaining -= got;
        }
    }

    public long FindLastOccurrence(byte[] needle, long maxScanBytes)
    {
        if (needle.Length == 0 || Length < needle.Length) return -1;
        var limit = maxScanBytes > 0 ? Math.Min(Length, maxScanBytes) : Length;
        var floorOff = Length - limit;
        const int chunkSize = 64 * 1024;
        var end = Length;
        while (end > floorOff)
        {
            var start = Math.Max(floorOff, end - chunkSize);
            var readEnd = Math.Min(Length, end + needle.Length);
            var chunk = ReadBytes(start, readEnd - start);
            if (chunk.Length >= needle.Length)
            {
                for (int i = chunk.Length - needle.Length; i >= 0; i--)
                {
                    if (chunk[i] != needle[0]) continue;
                    var ok = true;
                    for (int j = 1; j < needle.Length; j++) if (chunk[i + j] != needle[j]) { ok = false; break; }
                    if (ok) return start + i;
                }
            }
            if (start == floorOff) break;
            end = start;
        }
        return -1;
    }

    public void Dispose() => _stream.Dispose();
}

/// <summary>PDF 间接对象引用（N G R）。</summary>
public readonly record struct PdfIndirectRef(int Number, int Generation = 0);

/// <summary>
/// PDF 基础值模型（字典 / 数组 / 字符串 / 名称 / 数字 / 布尔 / null / 流 / 引用）。
/// </summary>
public sealed class PdfVal
{
    public enum ValKind { Null, Bool, Integer, Real, Name, String, HexString, Array, Dictionary, Stream, FileStream, StreamSlice, Ref }

    public ValKind Kind { get; private init; }
    public bool BoolValue { get; private init; }
    public long IntValue { get; private init; }
    public double RealValue { get; private init; }
    public string? StrValue { get; private init; }
    public byte[]? RawBytes { get; private init; }
    public List<PdfVal>? ArrayValue { get; private init; }
    public Dictionary<string, PdfVal>? DictValue { get; private init; }
    public byte[]? StreamData { get; private init; }
    public string? StreamFilePath { get; private init; }
    public long StreamFileOffset { get; private init; }
    public long StreamFileLength { get; private init; }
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
    public static PdfVal FileStream(Dictionary<string, PdfVal> dict, string filePath, bool compress) =>
        new() { Kind = ValKind.FileStream, DictValue = dict, StreamFilePath = filePath, CompressStream = compress };
    public static PdfVal StreamSlice(Dictionary<string, PdfVal> dict, long fileOffset, long length) =>
        new() { Kind = ValKind.StreamSlice, DictValue = dict, StreamFileOffset = fileOffset, StreamFileLength = length };
    public static PdfVal Ref(int number, int gen = 0) => new() { Kind = ValKind.Ref, RefValue = new PdfIndirectRef(number, gen) };

    public bool IsStream => Kind is ValKind.Stream or ValKind.FileStream or ValKind.StreamSlice;
    public Dictionary<string, PdfVal>? AsDict => (Kind == ValKind.Dictionary || IsStream) ? DictValue : null;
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
            case PdfVal.ValKind.FileStream:
            case PdfVal.ValKind.StreamSlice:
                // 二进制流由 SerializeObjectBytes / WriteObjectToStream 处理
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

    internal static void WriteObjectToStream(PdfVal value, Stream dest, IPdfByteSource? source)
    {
        if (value.Kind == PdfVal.ValKind.FileStream)
        {
            var dict = new Dictionary<string, PdfVal>(value.DictValue ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);
            var filePath = value.StreamFilePath ?? throw new FileNotFoundException("缺少待嵌入流文件路径");
            var fi = new FileInfo(filePath);
            if (!fi.Exists) throw new FileNotFoundException("找不到待嵌入的媒体文件", filePath);
            if (value.CompressStream && !dict.ContainsKey("Filter") && fi.Length <= 32L * 1024 * 1024)
            {
                var raw = File.ReadAllBytes(filePath);
                var compressed = DeflateZlib(raw);
                if (compressed is not null && compressed.Length > 0)
                {
                    dict["Filter"] = PdfVal.Name("FlateDecode");
                    dict["Length"] = PdfVal.Int(compressed.Length);
                    var hdrC = Encoding.UTF8.GetBytes(Serialize(PdfVal.Dict(dict)) + "\nstream\n");
                    dest.Write(hdrC, 0, hdrC.Length);
                    dest.Write(compressed, 0, compressed.Length);
                    var ftrC = Encoding.ASCII.GetBytes("\nendstream");
                    dest.Write(ftrC, 0, ftrC.Length);
                    return;
                }
            }
            dict["Length"] = PdfVal.Int(fi.Length);
            var hdr = Encoding.UTF8.GetBytes(Serialize(PdfVal.Dict(dict)) + "\nstream\n");
            dest.Write(hdr, 0, hdr.Length);
            using (var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 65536))
            {
                var buf = new byte[4 * 1024 * 1024];
                int n;
                while ((n = fs.Read(buf, 0, buf.Length)) > 0) dest.Write(buf, 0, n);
            }
            var ftr = Encoding.ASCII.GetBytes("\nendstream");
            dest.Write(ftr, 0, ftr.Length);
            return;
        }
        if (value.Kind == PdfVal.ValKind.StreamSlice)
        {
            if (source is null) throw new InvalidDataException("缺少原始流字节源");
            var dict = new Dictionary<string, PdfVal>(value.DictValue ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);
            dict["Length"] = PdfVal.Int(value.StreamFileLength);
            var hdr = Encoding.UTF8.GetBytes(Serialize(PdfVal.Dict(dict)) + "\nstream\n");
            dest.Write(hdr, 0, hdr.Length);
            source.CopyRangeTo(value.StreamFileOffset, value.StreamFileLength, dest);
            var ftr = Encoding.ASCII.GetBytes("\nendstream");
            dest.Write(ftr, 0, ftr.Length);
            return;
        }
        var bytes = SerializeObjectBytes(value);
        dest.Write(bytes, 0, bytes.Length);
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

/// <summary>PDF 字节词法解析器（兼容间接引用 /Length、64 位流式文件源、十六进制名称、UTF-16 字符串、字典/数组/流）。</summary>
public sealed class PdfByteParser
{
    private const long StreamSliceThreshold = 16L * 1024 * 1024;
    private readonly IPdfByteSource _source;
    private readonly Func<int, long?>? _resolveLengthObj;
    private readonly bool _skipStreamPayload;

    internal PdfByteParser(IPdfByteSource source, long position = 0, Func<int, long?>? resolveLengthObj = null, bool skipStreamPayload = false)
    {
        _source = source;
        Position = position;
        _resolveLengthObj = resolveLengthObj;
        _skipStreamPayload = skipStreamPayload;
    }

    public PdfByteParser(byte[] bytes, int position = 0, Func<int, int?>? resolveLengthObj = null, bool skipStreamPayload = false)
        : this(new ArrayByteSource(bytes), position, resolveLengthObj is null ? null : n => resolveLengthObj(n), skipStreamPayload)
    {
    }

    public long Position { get; set; }

    private static bool IsWhite(byte b) => b == 0x00 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D || b == 0x20;
    private static bool IsDelimiter(byte b) => b == '(' || b == ')' || b == '<' || b == '>' || b == '[' || b == ']' || b == '{' || b == '}' || b == '/' || b == '%';

    public void SkipWhitespace()
    {
        while (Position < _source.Length)
        {
            var b = _source.ReadByte(Position);
            if (IsWhite(b)) Position++;
            else if (b == '%')
            {
                while (Position < _source.Length)
                {
                    var c = _source.ReadByte(Position);
                    if (c == '\n' || c == '\r') break;
                    Position++;
                }
            }
            else break;
        }
    }

    private bool MatchKeyword(string kw)
    {
        SkipWhitespace();
        var kb = Encoding.ASCII.GetBytes(kw);
        if (Position + kb.Length > _source.Length) return false;
        for (int i = 0; i < kb.Length; i++) if (_source.ReadByte(Position + i) != kb[i]) return false;
        var after = Position + kb.Length;
        if (after < _source.Length)
        {
            var ab = _source.ReadByte(after);
            if (!IsWhite(ab) && !IsDelimiter(ab)) return false;
        }
        Position = after;
        return true;
    }

    public PdfVal? ParseValue(int maxDepth = 32)
    {
        if (maxDepth <= 0) return null;
        SkipWhitespace();
        if (Position >= _source.Length) return null;
        var b = _source.ReadByte(Position);

        if (b >= '0' && b <= '9')
        {
            var save = Position;
            var n1 = ReadInteger();
            SkipWhitespace();
            if (Position < _source.Length)
            {
                var nb = _source.ReadByte(Position);
                if (nb >= '0' && nb <= '9')
                {
                    var n2 = ReadInteger();
                    SkipWhitespace();
                    if (MatchKeyword("R")) return PdfVal.Ref(n1, n2);
                }
            }
            Position = save;
            return ReadNumber();
        }

        if (b == '/') return PdfVal.Name(ReadName());
        if (b == '(') return ReadLiteralString();
        if (b == '<')
        {
            if (Position + 1 < _source.Length && _source.ReadByte(Position + 1) == '<')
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
                if (Position >= _source.Length) break;
                if (_source.ReadByte(Position) == ']') { Position++; break; }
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
        if (Position < _source.Length)
        {
            var b0 = _source.ReadByte(Position);
            if (b0 == '-' || b0 == '+') Position++;
        }
        var hasDigit = false;
        var hasDot = false;
        while (Position < _source.Length)
        {
            var c = _source.ReadByte(Position);
            if (c >= '0' && c <= '9') { hasDigit = true; Position++; }
            else if (c == '.' && !hasDot) { hasDot = true; Position++; }
            else break;
        }
        if (!hasDigit) { Position = start; return null; }
        var s = Encoding.ASCII.GetString(_source.ReadBytes(start, Position - start));
        if (hasDot && double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d)) return PdfVal.Real(d);
        if (long.TryParse(s, NumberStyles.Integer, CultureInfo.InvariantCulture, out var l)) return PdfVal.Int(l);
        if (double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d2)) return PdfVal.Real(d2);
        return null;
    }

    private int ReadInteger()
    {
        var sign = 1;
        if (Position < _source.Length)
        {
            var b0 = _source.ReadByte(Position);
            if (b0 == '-') { sign = -1; Position++; }
            else if (b0 == '+') Position++;
        }
        var n = 0L;
        while (Position < _source.Length)
        {
            var c = _source.ReadByte(Position);
            if (c < '0' || c > '9') break;
            if (n < 1_000_000_000_000L) n = n * 10 + (c - '0');
            Position++;
        }
        return (int)Math.Clamp(n * sign, int.MinValue, int.MaxValue);
    }

    private string ReadName()
    {
        Position++; // '/'
        var outBytes = new List<byte>();
        while (Position < _source.Length)
        {
            var b = _source.ReadByte(Position);
            if (IsWhite(b) || IsDelimiter(b)) break;
            if (b == '#' && Position + 2 < _source.Length && TryHex(_source.ReadByte(Position + 1), out var hi) && TryHex(_source.ReadByte(Position + 2), out var lo))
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
        while (Position < _source.Length && depth > 0)
        {
            var b = _source.ReadByte(Position++);
            if (b == '\\')
            {
                if (Position >= _source.Length) break;
                var esc = _source.ReadByte(Position++);
                switch (esc)
                {
                    case (byte)'n': raw.Add(0x0A); break;
                    case (byte)'r': raw.Add(0x0D); break;
                    case (byte)'t': raw.Add(0x09); break;
                    case (byte)'b': raw.Add(0x08); break;
                    case (byte)'f': raw.Add(0x0C); break;
                    case (byte)'(': case (byte)')': case (byte)'\\': raw.Add(esc); break;
                    case 0x0D: if (Position < _source.Length && _source.ReadByte(Position) == 0x0A) Position++; break;
                    case 0x0A: break;
                    default:
                        if (esc >= '0' && esc <= '7')
                        {
                            var v = esc - '0';
                            for (int k = 0; k < 2; k++)
                            {
                                if (Position < _source.Length)
                                {
                                    var d = _source.ReadByte(Position);
                                    if (d >= '0' && d <= '7') { v = v * 8 + (d - '0'); Position++; }
                                    else break;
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
            return PdfVal.HexStr(rawBytes);
        }
        return PdfVal.Str(PdfVal.DecodePdfStringBytes(rawBytes));
    }

    private PdfVal ReadHexString()
    {
        Position++; // '<'
        var nibbles = new List<byte>();
        while (Position < _source.Length)
        {
            var b = _source.ReadByte(Position);
            if (b == '>') { Position++; break; }
            if (TryHex(b, out var h)) nibbles.Add((byte)h);
            Position++;
        }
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
            if (Position >= _source.Length) break;
            if (_source.ReadByte(Position) == '>' && Position + 1 < _source.Length && _source.ReadByte(Position + 1) == '>') { Position += 2; break; }
            if (_source.ReadByte(Position) != '/') { Position++; continue; }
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
            if (Position < _source.Length && _source.ReadByte(Position) == 0x0D) Position++;
            if (Position < _source.Length && _source.ReadByte(Position) == 0x0A) Position++;
            var streamStart = Position;
            var streamEnd = Position;
            long? length = null;
            if (dict.TryGetValue("Length", out var lenVal))
            {
                if (lenVal.AsInt is long directLen) length = directLen;
                else if (lenVal.Kind == PdfVal.ValKind.Ref && _resolveLengthObj != null)
                    length = _resolveLengthObj(lenVal.RefValue.Number);
            }
            if (length is long len && len >= 0 && streamStart + len <= _source.Length)
            {
                streamEnd = streamStart + len;
                Position = streamEnd;
                SkipWhitespace();
                MatchKeyword("endstream");
            }
            else
            {
                var marker = Encoding.ASCII.GetBytes("endstream");
                var idx = streamStart;
                long found = -1;
                const int chunkSize = 64 * 1024;
                while (idx + marker.Length <= _source.Length)
                {
                    var readLen = Math.Min((long)(chunkSize + marker.Length), _source.Length - idx);
                    var chunk = _source.ReadBytes(idx, readLen);
                    if (chunk.Length < marker.Length) break;
                    var searchEnd = chunk.Length - marker.Length;
                    for (int ci = 0; ci <= searchEnd; ci++)
                    {
                        if (chunk[ci] != marker[0]) continue;
                        var ok = true;
                        for (int j = 1; j < marker.Length; j++) if (chunk[ci + j] != marker[j]) { ok = false; break; }
                        if (ok) { found = idx + ci; break; }
                    }
                    if (found >= 0) break;
                    if (idx + readLen >= _source.Length) break;
                    idx += chunkSize;
                }
                if (found < 0)
                {
                    Position = _source.Length;
                    streamEnd = _source.Length;
                }
                else
                {
                    streamEnd = found;
                    if (streamEnd > streamStart && _source.ReadByte(streamEnd - 1) == 0x0A)
                    {
                        streamEnd--;
                        if (streamEnd > streamStart && _source.ReadByte(streamEnd - 1) == 0x0D) streamEnd--;
                    }
                    else if (streamEnd > streamStart && _source.ReadByte(streamEnd - 1) == 0x0D)
                    {
                        streamEnd--;
                    }
                    Position = found + marker.Length;
                }
            }
            var payloadLen = Math.Max(0L, streamEnd - streamStart);
            if (_source.IsFileBacked && payloadLen > StreamSliceThreshold)
            {
                return PdfVal.StreamSlice(dict, streamStart, payloadLen);
            }
            var payload = _source.ReadBytes(streamStart, payloadLen);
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
public sealed class PdfIncrementalUpdater : IDisposable
{
    private readonly IPdfByteSource _source;
    private readonly string? _originalFilePath;
    private readonly Dictionary<int, (long Offset, int Gen)> _objectOffsets = new();
    private readonly Dictionary<int, (int StmNum, int Index)> _objStmLocations = new();
    private readonly Dictionary<int, Dictionary<int, PdfVal>> _expandedObjectStreams = new();
    private readonly Dictionary<int, PdfVal> _modifiedObjects = new();
    private readonly Dictionary<int, PdfVal> _newObjects = new();
    private readonly HashSet<int> _resolvingLengthObjs = new();

    public byte[] OriginalData => _source is ArrayByteSource arr ? arr.Data : Array.Empty<byte>();
    public PdfIndirectRef RootRef { get; private set; }
    public PdfIndirectRef? InfoRef { get; private set; }
    public int Size { get; private set; }
    public long PrevXRefOffset { get; private set; }
    public bool LatestXRefIsStream { get; private set; }
    public Dictionary<string, PdfVal> TrailerExtras { get; } = new(StringComparer.Ordinal);

    private int _nextObjectNumber;

    public PdfIncrementalUpdater(byte[] pdfBytes)
        : this(new ArrayByteSource(pdfBytes), null)
    {
    }

    /// <summary>以流式只读共享文件句柄打开任意大小 PDF（零内存拷贝，支持多 GB 视频 PDF）。</summary>
    public PdfIncrementalUpdater(string filePath)
        : this(new FileByteSource(filePath), filePath)
    {
    }

    private PdfIncrementalUpdater(IPdfByteSource source, string? originalFilePath)
    {
        _source = source;
        _originalFilePath = originalFilePath;
        try
        {
            var headLen = Math.Min(1024L, _source.Length);
            var headBytes = _source.ReadBytes(0, headLen);
            if (_source.Length < 16 || Encoding.ASCII.GetString(headBytes).IndexOf("%PDF-", StringComparison.Ordinal) < 0)
                throw new InvalidDataException("缺少 %PDF- 文件头");

            var needle = "startxref"u8.ToArray();
            var sx = _source.FindLastOccurrence(needle, 1024L * 1024L);
            if (sx < 0) sx = _source.FindLastOccurrence(needle, 0);
            if (sx < 0) throw new InvalidDataException("未找到 startxref");

            var p = new PdfByteParser(_source, sx + 9);
            p.SkipWhitespace();
            var start = p.Position;
            while (p.Position < _source.Length && p.Position - start < 24)
            {
                var ch = _source.ReadByte(p.Position);
                if (ch < '0' || ch > '9') break;
                p.Position++;
            }
            var offNum = long.Parse(Encoding.ASCII.GetString(_source.ReadBytes(start, p.Position - start)), CultureInfo.InvariantCulture);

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
        }
        catch
        {
            _source.Dispose();
            throw;
        }
    }

    public void Dispose() => _source.Dispose();

    private long _latestXRefOffsetField;
    public long LatestXRefOffset => _latestXRefOffsetField;

    private PdfVal? ResolveValue(PdfVal? v)
    {
        if (v == null) return null;
        if (v.Kind == PdfVal.ValKind.Ref) return Object(v.RefValue.Number) ?? v;
        return v;
    }

    private Dictionary<string, PdfVal>? ResolveObjectDict(PdfVal? v) => ResolveValue(v)?.AsDict;

    private void LoadXRefChain(long startOffset, Dictionary<string, PdfVal> latestTrailer)
    {
        var visited = new HashSet<long>();
        var seenObjects = new HashSet<int>();
        long? current = startOffset;
        var firstSection = true;
        while (current is long off && off > 0 && off < _source.Length && !visited.Contains(off))
        {
            visited.Add(off);
            var p = new PdfByteParser(_source, off);
            p.SkipWhitespace();
            var isClassic = p.Position + 4 <= _source.Length &&
                _source.ReadByte(p.Position) == 'x' && _source.ReadByte(p.Position + 1) == 'r' &&
                _source.ReadByte(p.Position + 2) == 'e' && _source.ReadByte(p.Position + 3) == 'f';

            var directEntries = new Dictionary<int, (long Offset, int Gen)>();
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
                    var stmDirect = new Dictionary<int, (long Offset, int Gen)>();
                    var stmObjStm = new Dictionary<int, (int StmNum, int Index)>();
                    var stmFree = new Dictionary<int, int>();
                    ReadXRefStreamSection(xso, stmDirect, stmObjStm, stmFree);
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
            else
            {
                foreach (var key in new[] { "Root", "Info", "ID", "Encrypt" })
                {
                    if (!latestTrailer.ContainsKey(key) && trailerDict.TryGetValue(key, out var tv))
                        latestTrailer[key] = tv;
                }
            }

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

            current = trailerDict.TryGetValue("Prev", out var pv) && pv.AsInt.HasValue ? pv.AsInt.Value : (long?)null;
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
        long offset,
        Dictionary<int, (long Offset, int Gen)> directEntries,
        Dictionary<int, int> freeEntries)
    {
        var p = new PdfByteParser(_source, offset + 4);
        while (true)
        {
            p.SkipWhitespace();
            if (p.Position >= _source.Length) break;
            if (p.Position + 7 <= _source.Length && Encoding.ASCII.GetString(_source.ReadBytes(p.Position, 7)) == "trailer")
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
                while (p.Position < _source.Length)
                {
                    var b = _source.ReadByte(p.Position);
                    if (b == '\n' || b == '\r') break;
                    p.Position++;
                }
                var line = Encoding.ASCII.GetString(_source.ReadBytes(lineStart, p.Position - lineStart));
                var parts = line.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length >= 3 && long.TryParse(parts[0], out var o) && int.TryParse(parts[1], out var g))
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
                if (p.Position < _source.Length && _source.ReadByte(p.Position) == 0x0D) p.Position++;
                if (p.Position < _source.Length && _source.ReadByte(p.Position) == 0x0A) p.Position++;
            }
        }
        throw new InvalidDataException("xref 未找到 trailer");
    }

    private Dictionary<string, PdfVal> ReadXRefStreamSection(
        long offset,
        Dictionary<int, (long Offset, int Gen)> directEntries,
        Dictionary<int, (int StmNum, int Index)> objStmEntries,
        Dictionary<int, int> freeEntries)
    {
        var obj = ParseIndirectObjectAt(offset);
        if (obj == null || !obj.IsStream || obj.DictValue == null)
            throw new InvalidDataException("xref stream 对象解析失败");
        var dict = obj.DictValue;
        var rawStream = obj.Kind == PdfVal.ValKind.StreamSlice
            ? _source.ReadBytes(obj.StreamFileOffset, obj.StreamFileLength)
            : (obj.StreamData ?? Array.Empty<byte>());
        var decoded = DecodeStreamData(dict, rawStream);
        if (decoded == null)
        {
            if (dict.ContainsKey("Filter")) throw new InvalidDataException("xref stream 解码失败（不支持或损坏的压缩过滤器）");
            decoded = rawStream;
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
        long ReadField64(int width, long defaultVal)
        {
            if (width <= 0) return defaultVal;
            if (pos + width > b.Length) { pos = b.Length; return 0; }
            ulong v = 0;
            for (int i = 0; i < width; i++) v = (v << 8) | b[pos + i];
            pos += width;
            return (long)v;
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
                var type = (int)ReadField64(w0, 1);
                var f2 = ReadField64(w1, 0);
                var f3 = (int)ReadField64(w2, 0);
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
                    objStmEntries[num] = ((int)f2, f3);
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
        var obj = RawDirectObject(stmNum);
        if (obj == null || !obj.IsStream || obj.DictValue == null) return null;
        var rawBytes = obj.Kind == PdfVal.ValKind.StreamSlice
            ? _source.ReadBytes(obj.StreamFileOffset, obj.StreamFileLength)
            : (obj.StreamData ?? Array.Empty<byte>());
        var raw = DecodeStreamData(obj.DictValue, rawBytes);
        if (raw == null) return null;
        var dict = obj.DictValue;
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
            var parser = new PdfByteParser(raw[(start)..end], 0, n2 => (int?)ResolveLengthFromRawObject(n2));
            var val = parser.ParseValue();
            if (val != null) result[objNum] = val;
        }
        _expandedObjectStreams[stmNum] = result;
        return result;
    }

    private long? ResolveLengthFromRawObject(int objNum)
    {
        if (!_resolvingLengthObjs.Add(objNum)) return null;
        try
        {
            if (_objectOffsets.TryGetValue(objNum, out var entry) && entry.Offset > 0)
            {
                var obj = ParseIndirectObjectAt(entry.Offset);
                if (obj?.AsInt is long l) return l;
            }
            if (_objStmLocations.TryGetValue(objNum, out var loc))
            {
                var stm = LoadObjectStream(loc.StmNum);
                if (stm != null && stm.TryGetValue(objNum, out var val) && val.AsInt is long l2) return l2;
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

    private PdfVal? ParseIndirectObjectAt(long offset)
    {
        if (offset < 0 || offset >= _source.Length) return null;
        var p = new PdfByteParser(_source, offset, ResolveLengthFromRawObject);
        p.SkipWhitespace();
        if (p.ParseValue()?.AsInt == null) return null;
        if (p.ParseValue()?.AsInt == null) return null;
        p.SkipWhitespace();
        if (p.Position + 3 > _source.Length || _source.ReadByte(p.Position) != 'o' || _source.ReadByte(p.Position + 1) != 'b' || _source.ReadByte(p.Position + 2) != 'j') return null;
        p.Position += 3;
        return p.ParseValue();
    }

    private PdfVal? ParseIndirectObjectHeaderAt(long offset)
    {
        if (offset < 0 || offset >= _source.Length) return null;
        var p = new PdfByteParser(_source, offset, ResolveLengthFromRawObject, skipStreamPayload: true);
        p.SkipWhitespace();
        if (p.ParseValue()?.AsInt == null) return null;
        if (p.ParseValue()?.AsInt == null) return null;
        p.SkipWhitespace();
        if (p.Position + 3 > _source.Length || _source.ReadByte(p.Position) != 'o' || _source.ReadByte(p.Position + 1) != 'b' || _source.ReadByte(p.Position + 2) != 'j') return null;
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

    public long? StreamByteLength(int number)
    {
        var obj = Object(number);
        if (obj == null || !obj.IsStream) return null;
        var sizeInParams = ResolvedDict(obj.DictValue?.GetValueOrDefault("Params"))?.GetValueOrDefault("Size")?.AsInt;
        if (sizeInParams.HasValue) return sizeInParams.Value;
        return obj.Kind switch
        {
            PdfVal.ValKind.StreamSlice => obj.StreamFileLength,
            PdfVal.ValKind.FileStream when obj.StreamFilePath != null && File.Exists(obj.StreamFilePath) => new FileInfo(obj.StreamFilePath).Length,
            PdfVal.ValKind.Stream => obj.StreamData?.LongLength ?? 0L,
            _ => null
        };
    }

    public byte[]? DecodedStreamBytes(int number)
    {
        var obj = Object(number);
        if (obj == null || !obj.IsStream || obj.DictValue == null) return null;
        byte[] raw;
        if (obj.Kind == PdfVal.ValKind.StreamSlice)
            raw = _source.ReadBytes(obj.StreamFileOffset, obj.StreamFileLength);
        else if (obj.Kind == PdfVal.ValKind.FileStream && obj.StreamFilePath != null)
            raw = File.ReadAllBytes(obj.StreamFilePath);
        else if (obj.StreamData != null)
            raw = obj.StreamData;
        else
            return null;
        return DecodeStreamData(obj.DictValue, raw) ?? raw;
    }

    /// <summary>流式导出解码后的流对象到目标 Stream（无 Filter 大视频零内存峰值，支持任意 GB 级视频）。</summary>
    public bool CopyDecodedStreamTo(int number, Stream output)
    {
        var obj = Object(number);
        if (obj == null || !obj.IsStream || obj.DictValue == null) return false;
        if (obj.Kind == PdfVal.ValKind.StreamSlice)
        {
            var hasFilter = obj.DictValue.TryGetValue("Filter", out var rf) && ResolveValue(rf) is { Kind: not PdfVal.ValKind.Null };
            if (!hasFilter)
            {
                _source.CopyRangeTo(obj.StreamFileOffset, obj.StreamFileLength, output);
                return true;
            }
            var decoded = DecodedStreamBytes(number);
            if (decoded == null) return false;
            output.Write(decoded, 0, decoded.Length);
            return true;
        }
        if (obj.Kind == PdfVal.ValKind.FileStream && obj.StreamFilePath != null && File.Exists(obj.StreamFilePath))
        {
            using var fs = new FileStream(obj.StreamFilePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 65536);
            fs.CopyTo(output, 4 * 1024 * 1024);
            return true;
        }
        if (obj.StreamData != null)
        {
            var data = DecodeStreamData(obj.DictValue, obj.StreamData) ?? obj.StreamData;
            output.Write(data, 0, data.Length);
            return true;
        }
        return false;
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
        var dir = Path.GetDirectoryName(Path.GetFullPath(outputPath));
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var tmp = outputPath + ".gerbee-tmp-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".pdf";
        try
        {
            using (var fs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None, 65536))
            {
                _source.CopyRangeTo(0, _source.Length, fs);
                if (_source.Length == 0 || (_source.ReadByte(_source.Length - 1) != (byte)'\n' && _source.ReadByte(_source.Length - 1) != (byte)'\r'))
                    fs.WriteByte((byte)'\n');

                var toWrite = new Dictionary<int, PdfVal>(_newObjects);
                foreach (var kv in _modifiedObjects) toWrite[kv.Key] = kv.Value;

                if (!string.IsNullOrWhiteSpace(newVersion))
                {
                    var cat = new Dictionary<string, PdfVal>(ResolvedObject(RootRef.Number)?.AsDict ?? new Dictionary<string, PdfVal>(StringComparer.Ordinal), StringComparer.Ordinal);
                    cat["Version"] = PdfVal.Name(newVersion!);
                    toWrite[RootRef.Number] = PdfVal.Dict(cat);
                }

                var allOffsets = new Dictionary<int, (long Offset, int Gen)>();
                foreach (var kv in toWrite.OrderBy(k => k.Key))
                {
                    var gen = _objectOffsets.TryGetValue(kv.Key, out var origEntry) && origEntry.Offset > 0
                        ? Math.Clamp(origEntry.Gen, 0, 65535)
                        : 0;
                    allOffsets[kv.Key] = (fs.Position, gen);
                    WriteAscii(fs, $"{kv.Key} {gen} obj\n");
                    PdfValueSerializer.WriteObjectToStream(kv.Value, fs, _source);
                    WriteAscii(fs, "\nendobj\n");
                }

                var maxObjNum = Math.Max(_nextObjectNumber - 1, allOffsets.Keys.DefaultIfEmpty(0).Max());
                Size = Math.Max(Size, maxObjNum + 1);
                var prevXRef = PrevXRefOffset;
                var xrefOffset = fs.Position;

                var trailerDict = new Dictionary<string, PdfVal>(StringComparer.Ordinal)
                {
                    ["Size"] = PdfVal.Int(Size),
                    ["Root"] = PdfVal.Ref(RootRef.Number, RootRef.Generation),
                    ["Prev"] = PdfVal.Int(prevXRef)
                };
                if (InfoRef.HasValue) trailerDict["Info"] = PdfVal.Ref(InfoRef.Value.Number, InfoRef.Value.Generation);
                if (TrailerExtras.TryGetValue("ID", out var idV)) trailerDict["ID"] = idV;

                var maxAnyOffset = Math.Max(xrefOffset, allOffsets.Values.Select(x => x.Offset).DefaultIfEmpty(0L).Max());
                var mustUseXRefStream = LatestXRefIsStream || maxAnyOffset > 9_999_999_999L;

                if (mustUseXRefStream)
                {
                    var offsetsMap = new Dictionary<int, (long Offset, int Gen)>(allOffsets);
                    var xobjNum = _nextObjectNumber++;
                    offsetsMap[xobjNum] = (xrefOffset, 0);
                    Size = Math.Max(Size, xobjNum + 1);
                    trailerDict["Size"] = PdfVal.Int(Size);
                    trailerDict["Type"] = PdfVal.Name("XRef");

                    var idxArr = new List<PdfVal>();
                    var pairs = new List<(int Num, long Offset, int Gen)>();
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
                    var maxOffVal = pairs.Count > 0 ? pairs.Max(x => x.Offset) : 0L;
                    var wOffset = maxOffVal > uint.MaxValue ? 8 : 4;
                    using var ps = new MemoryStream();
                    foreach (var (_, offVal, genVal) in pairs)
                    {
                        var u64 = (ulong)Math.Max(0L, offVal);
                        var gen = (ushort)Math.Clamp(genVal, 0, 65535);
                        ps.WriteByte(0x01);
                        for (int shift = (wOffset - 1) * 8; shift >= 0; shift -= 8)
                            ps.WriteByte((byte)((u64 >> shift) & 0xFF));
                        ps.WriteByte((byte)((gen >> 8) & 0xFF));
                        ps.WriteByte((byte)(gen & 0xFF));
                    }
                    trailerDict["Index"] = PdfVal.Arr(idxArr);
                    trailerDict["W"] = PdfVal.Arr(new[] { PdfVal.Int(1), PdfVal.Int(wOffset), PdfVal.Int(2) });

                    WriteAscii(fs, $"{xobjNum} 0 obj\n");
                    var sbytes = PdfValueSerializer.SerializeObjectBytes(PdfVal.Stream(trailerDict, ps.ToArray(), compress: true));
                    fs.Write(sbytes, 0, sbytes.Length);
                    WriteAscii(fs, $"\nendobj\nstartxref\n{xrefOffset}\n%%EOF\n");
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
                    WriteAscii(fs, sb.ToString());
                    WriteAscii(fs, "trailer\n");
                    WriteAscii(fs, PdfValueSerializer.Serialize(PdfVal.Dict(trailerDict)));
                    WriteAscii(fs, $"\nstartxref\n{xrefOffset}\n%%EOF\n");
                }
            }
            File.Move(tmp, outputPath, overwrite: true);
            if (!_source.IsFileBacked && new FileInfo(outputPath).Length <= 64L * 1024 * 1024)
            {
                return File.ReadAllBytes(outputPath);
            }
            return Array.Empty<byte>();
        }
        finally
        {
            if (File.Exists(tmp))
            {
                try { File.Delete(tmp); } catch { }
            }
        }
    }

    private static void WriteAscii(Stream s, string text)
    {
        var bytes = Encoding.ASCII.GetBytes(text);
        s.Write(bytes, 0, bytes.Length);
    }
}
