// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import Compression
import Darwin

// MARK: - 随机访问字节源（支持内存字节与超大文件流式读取，零内存峰值）

public protocol PDFByteSource: AnyObject {
    var count: Int64 { get }
    var isFileBacked: Bool { get }
    func byte(at offset: Int64) -> UInt8
    func readBytes(offset: Int64, length: Int) -> [UInt8]
    func readData(offset: Int64, length: Int64) -> Data
    func copyRange(offset: Int64, length: Int64, to handle: FileHandle) throws
    func findLastOccurrence(of needle: [UInt8], maxScanBytes: Int64) -> Int64?
}

public final class MemoryPDFByteSource: PDFByteSource {
    public let bytes: [UInt8]
    public var count: Int64 { Int64(bytes.count) }
    public var isFileBacked: Bool { false }

    public init(bytes: [UInt8]) { self.bytes = bytes }
    public convenience init(data: Data) { self.init(bytes: [UInt8](data)) }

    public func byte(at offset: Int64) -> UInt8 {
        bytes[Int(offset)]
    }

    public func readBytes(offset: Int64, length: Int) -> [UInt8] {
        let s = max(0, min(bytes.count, Int(offset)))
        let e = max(s, min(bytes.count, s + max(0, length)))
        return Array(bytes[s..<e])
    }

    public func readData(offset: Int64, length: Int64) -> Data {
        let s = max(0, min(Int64(bytes.count), offset))
        let e = max(s, min(Int64(bytes.count), s + max(0, length)))
        return Data(bytes[Int(s)..<Int(e)])
    }

    public func copyRange(offset: Int64, length: Int64, to handle: FileHandle) throws {
        let s = max(0, min(Int64(bytes.count), offset))
        let e = max(s, min(Int64(bytes.count), s + max(0, length)))
        guard e > s else { return }
        let chunkSize = 4 * 1024 * 1024
        var cur = Int(s)
        let end = Int(e)
        while cur < end {
            let n = min(chunkSize, end - cur)
            try handle.write(contentsOf: Data(bytes[cur..<(cur + n)]))
            cur += n
        }
    }

    public func findLastOccurrence(of needle: [UInt8], maxScanBytes: Int64) -> Int64? {
        guard !needle.isEmpty, bytes.count >= needle.count else { return nil }
        let minIdx = maxScanBytes > 0 ? max(0, bytes.count - Int(min(Int64(bytes.count), maxScanBytes))) : 0
        var i = bytes.count - needle.count
        while i >= minIdx {
            if bytes[i] == needle[0] {
                var ok = true
                for j in 1..<needle.count where bytes[i + j] != needle[j] { ok = false; break }
                if ok { return Int64(i) }
            }
            if i == 0 { break }
            i -= 1
        }
        return nil
    }
}

public final class FilePDFByteSource: PDFByteSource {
    public let url: URL
    private let fd: Int32
    public let count: Int64
    public var isFileBacked: Bool { true }

    private let lock = NSLock()
    private var cacheStart: Int64 = -1
    private var cacheData: [UInt8] = []
    private let windowSize = 128 * 1024

    public init(url: URL) throws {
        self.url = url
        let opened = url.withUnsafeFileSystemRepresentation { ptr -> Int32 in
            guard let ptr else { return -1 }
            return Darwin.open(ptr, O_RDONLY)
        }
        guard opened >= 0 else {
            throw PDFIncrementalError.invalidPDF("无法打开文件：\(url.lastPathComponent)")
        }
        self.fd = opened
        var st = stat()
        guard fstat(opened, &st) == 0 else {
            Darwin.close(opened)
            throw PDFIncrementalError.invalidPDF("无法读取文件大小：\(url.lastPathComponent)")
        }
        self.count = Int64(st.st_size)
    }

    deinit {
        Darwin.close(fd)
    }

    private func preadAll(offset: Int64, length: Int) -> [UInt8] {
        guard length > 0, offset >= 0, offset < count else { return [] }
        let toRead = Int(min(Int64(length), count - offset))
        var buf = [UInt8](repeating: 0, count: toRead)
        var got = 0
        buf.withUnsafeMutableBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return }
            while got < toRead {
                let n = Darwin.pread(fd, base.advanced(by: got), toRead - got, off_t(offset + Int64(got)))
                if n <= 0 { break }
                got += n
            }
        }
        if got < toRead { buf.removeSubrange(got..<toRead) }
        return buf
    }

    public func byte(at offset: Int64) -> UInt8 {
        guard offset >= 0, offset < count else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        if cacheStart >= 0, offset >= cacheStart, offset < cacheStart + Int64(cacheData.count) {
            return cacheData[Int(offset - cacheStart)]
        }
        let aligned = max(0, offset - 4096)
        let data = preadAll(offset: aligned, length: windowSize)
        cacheStart = aligned
        cacheData = data
        let idx = Int(offset - aligned)
        return (idx >= 0 && idx < data.count) ? data[idx] : 0
    }

    public func readBytes(offset: Int64, length: Int) -> [UInt8] {
        guard length > 0 else { return [] }
        if length <= windowSize / 2 {
            lock.lock()
            if cacheStart >= 0, offset >= cacheStart, offset + Int64(length) <= cacheStart + Int64(cacheData.count) {
                let s = Int(offset - cacheStart)
                let slice = Array(cacheData[s..<(s + length)])
                lock.unlock()
                return slice
            }
            lock.unlock()
        }
        return preadAll(offset: offset, length: length)
    }

    public func readData(offset: Int64, length: Int64) -> Data {
        guard length > 0, offset >= 0, offset < count else { return Data() }
        let clamped = min(length, count - offset)
        return Data(preadAll(offset: offset, length: Int(clamped)))
    }

    public func copyRange(offset: Int64, length: Int64, to handle: FileHandle) throws {
        guard length > 0, offset >= 0, offset < count else { return }
        var remaining = min(length, count - offset)
        var cur = offset
        let chunkSize = 4 * 1024 * 1024
        var buf = [UInt8](repeating: 0, count: Int(min(remaining, Int64(chunkSize))))
        while remaining > 0 {
            let want = Int(min(remaining, Int64(buf.count)))
            var got = 0
            buf.withUnsafeMutableBytes { rawPtr in
                guard let base = rawPtr.baseAddress else { return }
                while got < want {
                    let n = Darwin.pread(fd, base.advanced(by: got), want - got, off_t(cur + Int64(got)))
                    if n <= 0 { break }
                    got += n
                }
            }
            guard got > 0 else { break }
            try buf.withUnsafeBytes { rawPtr in
                let slice = UnsafeRawBufferPointer(start: rawPtr.baseAddress, count: got)
                try handle.write(contentsOf: slice)
            }
            cur += Int64(got)
            remaining -= Int64(got)
        }
    }

    public func findLastOccurrence(of needle: [UInt8], maxScanBytes: Int64) -> Int64? {
        guard !needle.isEmpty, count >= Int64(needle.count) else { return nil }
        let limit = maxScanBytes > 0 ? min(count, maxScanBytes) : count
        let floorOff = count - limit
        let chunkSize = 64 * 1024
        var end = count
        while end > floorOff {
            let start = max(floorOff, end - Int64(chunkSize))
            let readEnd = min(count, end + Int64(needle.count))
            let chunk = preadAll(offset: start, length: Int(readEnd - start))
            if chunk.count >= needle.count {
                var i = chunk.count - needle.count
                while i >= 0 {
                    if chunk[i] == needle[0] {
                        var ok = true
                        for j in 1..<needle.count where chunk[i + j] != needle[j] { ok = false; break }
                        if ok { return start + Int64(i) }
                    }
                    if i == 0 { break }
                    i -= 1
                }
            }
            if start == floorOff { break }
            end = start
        }
        return nil
    }
}

// MARK: - PDF 基础对象模型（用于增量更新读写）

/// PDF 间接对象引用（N G R）。
public struct PDFIndirectRef: Hashable, Sendable, Comparable {
    public let number: Int
    public let generation: Int
    public init(_ number: Int, _ generation: Int = 0) {
        self.number = number
        self.generation = generation
    }
    public static func < (lhs: PDFIndirectRef, rhs: PDFIndirectRef) -> Bool {
        lhs.number != rhs.number ? lhs.number < rhs.number : lhs.generation < rhs.generation
    }
}

/// PDF 基础值类型（字典 / 数组 / 字符串 / 十六进制字节串 / 名称 / 数字 / 布尔 / null / 流 / 引用）。
public indirect enum PDFValue: Sendable {
    case null
    case bool(Bool)
    case integer(Int)
    case real(Double)
    case name(String)
    case string(String, hex: Bool)
    case hexData(Data)
    case array([PDFValue])
    case dictionary([String: PDFValue])
    case stream(dict: [String: PDFValue], data: Data, compressed: Bool)
    case fileStream(dict: [String: PDFValue], fileURL: URL, compressed: Bool)
    case streamSlice(dict: [String: PDFValue], fileOffset: Int64, length: Int64)
    case ref(PDFIndirectRef)

    public var asDictionary: [String: PDFValue]? {
        switch self {
        case .dictionary(let d): return d
        case .stream(let d, _, _): return d
        case .fileStream(let d, _, _): return d
        case .streamSlice(let d, _, _): return d
        default: return nil
        }
    }

    public var isStream: Bool {
        switch self {
        case .stream, .fileStream, .streamSlice: return true
        default: return false
        }
    }

    public var asArray: [PDFValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var asName: String? {
        if case .name(let s) = self { return s }
        return nil
    }

    public var asString: String? {
        switch self {
        case .string(let s, _): return s
        case .hexData(let d): return PDFByteParser.decodePDFString([UInt8](d))
        default: return nil
        }
    }

    public var asData: Data? {
        switch self {
        case .hexData(let d): return d
        case .string(let s, _): return Data(s.utf8)
        default: return nil
        }
    }

    public var asInt: Int? {
        switch self {
        case .integer(let v): return v
        case .real(let v): return Int(v)
        default: return nil
        }
    }

    public var asBool: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    /// 若值是引用则沿对象表解析（最多跟随 8 层）。
    public func resolved(in map: [PDFIndirectRef: PDFValue]) -> PDFValue {
        var cur = self
        for _ in 0..<8 {
            if case .ref(let r) = cur, let next = map[r] {
                cur = next
            } else {
                break
            }
        }
        return cur
    }

    public func resolvedDict(in map: [PDFIndirectRef: PDFValue]) -> [String: PDFValue]? {
        resolved(in: map).asDictionary
    }

    public func resolvedArray(in map: [PDFIndirectRef: PDFValue]) -> [PDFValue]? {
        resolved(in: map).asArray
    }

    public static func pdfString(_ s: String) -> PDFValue {
        .string(s, hex: false)
    }
}

// MARK: - PDF 序列化器

public enum PDFValueSerializer {
    public static func serialize(_ value: PDFValue) -> String {
        switch value {
        case .null:
            return "null"
        case .bool(let b):
            return b ? "true" : "false"
        case .integer(let i):
            return String(i)
        case .real(let d):
            guard d.isFinite else { return "0" }
            if d == d.rounded(), abs(d) < 1e15 {
                return String(Int(d))
            }
            var s = String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), d)
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
            return s == "-0" ? "0" : s
        case .name(let raw):
            return "/" + encodeName(raw)
        case .hexData(let data):
            let bytes = data.map { String(format: "%02X", $0) }.joined()
            return "<" + bytes + ">"
        case .string(let text, let hex):
            if hex {
                let bytes = Data(text.utf8).map { String(format: "%02X", $0) }.joined()
                return "<" + bytes + ">"
            }
            // PDF 字符串优先使用 UTF-16BE（含非 ASCII 时），否则 PDFDocEncoding 近似 Latin1 安全转义
            let nonASCII = text.unicodeScalars.contains { $0.value > 126 || $0.value < 32 }
            if nonASCII {
                var bytes: [UInt8] = [0xFE, 0xFF]
                for u in text.utf16 {
                    bytes.append(UInt8((u >> 8) & 0xFF))
                    bytes.append(UInt8(u & 0xFF))
                }
                let hexStr = bytes.map { String(format: "%02X", $0) }.joined()
                return "<" + hexStr + ">"
            }
            let escaped = text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "(", with: "\\(")
                .replacingOccurrences(of: ")", with: "\\)")
                .replacingOccurrences(of: "\r", with: "\\r")
                .replacingOccurrences(of: "\n", with: "\\n")
            return "(\(escaped))"
        case .array(let arr):
            return "[" + arr.map { serialize($0) }.joined(separator: " ") + "]"
        case .dictionary(let dict):
            return serializeDict(dict)
        case .stream, .fileStream, .streamSlice:
            // 流含任意二进制字节，只能通过 serializeObjectData / writeObjectToHandle 序列化（带字节精确 Length）
            return "null"
        case .ref(let r):
            return "\(r.number) \(r.generation) R"
        }
    }

    /// 序列化一个完整间接对象的字节（支持包含任意二进制流数据，不会经过 UTF-8 编码损坏字节）。
    public static func serializeObjectData(_ value: PDFValue) -> Data {
        switch value {
        case .stream(let dict, let data, let compressed):
            var d = dict
            var payload = data
            if compressed && d["Filter"] == nil {
                if let zipped = deflateZlib(data) {
                    d["Filter"] = .name("FlateDecode")
                    payload = zipped
                }
            }
            d["Length"] = .integer(payload.count)
            let dictBytes = Data(serialize(.dictionary(d)).utf8)
            var out = Data("\n".utf8)
            out.append(dictBytes)
            out.append(Data("\nstream\n".utf8))
            out.append(payload)
            out.append(Data("\nendstream".utf8))
            return out
        default:
            return Data(serialize(value).utf8)
        }
    }

    /// 将任意 PDFValue（含大体积 fileStream / streamSlice）流式写入 FileHandle，零内存峰值。
    public static func writeObject(_ value: PDFValue, to handle: FileHandle, source: PDFByteSource?) throws {
        switch value {
        case .stream(let dict, let data, let compressed):
            var d = dict
            var payload = data
            if compressed && d["Filter"] == nil {
                if let zipped = deflateZlib(data) {
                    d["Filter"] = .name("FlateDecode")
                    payload = zipped
                }
            }
            d["Length"] = .integer(payload.count)
            try handle.write(contentsOf: Data("\n".utf8))
            try handle.write(contentsOf: Data(serialize(.dictionary(d)).utf8))
            try handle.write(contentsOf: Data("\nstream\n".utf8))
            if !payload.isEmpty { try handle.write(contentsOf: payload) }
            try handle.write(contentsOf: Data("\nendstream".utf8))

        case .fileStream(let dict, let fileURL, let compressed):
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            let fileLen = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            // 超大文件或要求不压缩时直接按 4MB 分块流式写出（免内存峰值）；小文件允许 compressed==true 走 zlib 压缩
            if compressed && dict["Filter"] == nil && fileLen <= 32 * 1024 * 1024,
               let raw = try? Data(contentsOf: fileURL), let zipped = deflateZlib(raw) {
                var d = dict
                d["Filter"] = .name("FlateDecode")
                d["Length"] = .integer(zipped.count)
                try handle.write(contentsOf: Data("\n".utf8))
                try handle.write(contentsOf: Data(serialize(.dictionary(d)).utf8))
                try handle.write(contentsOf: Data("\nstream\n".utf8))
                if !zipped.isEmpty { try handle.write(contentsOf: zipped) }
                try handle.write(contentsOf: Data("\nendstream".utf8))
                return
            }
            var d = dict
            d["Length"] = .integer(Int(fileLen))
            try handle.write(contentsOf: Data("\n".utf8))
            try handle.write(contentsOf: Data(serialize(.dictionary(d)).utf8))
            try handle.write(contentsOf: Data("\nstream\n".utf8))
            let reader = try FileHandle(forReadingFrom: fileURL)
            defer { try? reader.close() }
            while let chunk = try reader.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                try handle.write(contentsOf: chunk)
            }
            try handle.write(contentsOf: Data("\nendstream".utf8))

        case .streamSlice(let dict, let fileOffset, let length):
            guard let source else {
                throw PDFIncrementalError.invalidPDF("缺少原始流字节源")
            }
            var d = dict
            d["Length"] = .integer(Int(length))
            try handle.write(contentsOf: Data("\n".utf8))
            try handle.write(contentsOf: Data(serialize(.dictionary(d)).utf8))
            try handle.write(contentsOf: Data("\nstream\n".utf8))
            try source.copyRange(offset: fileOffset, length: length, to: handle)
            try handle.write(contentsOf: Data("\nendstream".utf8))

        default:
            try handle.write(contentsOf: Data(serialize(value).utf8))
        }
    }

    private static func serializeDict(_ dict: [String: PDFValue]) -> String {
        var s = "<<"
        for key in dict.keys.sorted() {
            s += " /" + encodeName(key) + " " + serialize(dict[key]!)
        }
        return s + " >>"
    }

    public static func encodeName(_ name: String) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.+".utf8)
        var out = String()
        for b in name.utf8 {
            if safe.contains(b) {
                out.append(Character(UnicodeScalar(b)))
            } else {
                out += String(format: "#%02X", b)
            }
        }
        return out
    }

    public static func deflateZlib(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data([0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01]) }
        // 先用系统 Compression 输出 raw deflate，再补 zlib 头 + Adler32
        let src = [UInt8](data)
        var dst = [UInt8](repeating: 0, count: src.count + src.count / 2 + 128)
        var written = dst.withUnsafeMutableBufferPointer { outBuf -> Int in
            src.withUnsafeBufferPointer { inBuf -> Int in
                compression_encode_buffer(outBuf.baseAddress!, outBuf.count, inBuf.baseAddress!, inBuf.count, nil, COMPRESSION_ZLIB)
            }
        }
        if written == 0 {
            dst = [UInt8](repeating: 0, count: src.count * 2 + 1024)
            written = dst.withUnsafeMutableBufferPointer { outBuf -> Int in
                src.withUnsafeBufferPointer { inBuf -> Int in
                    compression_encode_buffer(outBuf.baseAddress!, outBuf.count, inBuf.baseAddress!, inBuf.count, nil, COMPRESSION_ZLIB)
                }
            }
        }
        guard written > 0 else { return nil }
        var adlerA: UInt32 = 1
        var adlerB: UInt32 = 0
        for b in src {
            adlerA = (adlerA + UInt32(b)) % 65521
            adlerB = (adlerB + adlerA) % 65521
        }
        let adler = (adlerB << 16) | adlerA
        var out = Data([0x78, 0x9C])
        out.append(contentsOf: dst[0..<written])
        out.append(UInt8((adler >> 24) & 0xFF))
        out.append(UInt8((adler >> 16) & 0xFF))
        out.append(UInt8((adler >> 8) & 0xFF))
        out.append(UInt8(adler & 0xFF))
        return out
    }
}

// MARK: - PDF 词法与语法解析器（支持间接引用、流、ObjStm 解压）

public final class PDFByteParser {
    private static let streamSliceThreshold: Int64 = 16 * 1024 * 1024

    public let source: PDFByteSource
    public var pos: Int64
    private let resolveLength: ((PDFIndirectRef) -> Int64?)?
    private let skipStreamData: Bool

    public init(source: PDFByteSource, pos: Int64 = 0, resolveLength: ((PDFIndirectRef) -> Int64?)? = nil, skipStreamData: Bool = false) {
        self.source = source
        self.pos = pos
        self.resolveLength = resolveLength
        self.skipStreamData = skipStreamData
    }

    public convenience init(bytes: [UInt8], pos: Int = 0, resolveLength: ((PDFIndirectRef) -> Int?)? = nil, skipStreamData: Bool = false) {
        self.init(
            source: MemoryPDFByteSource(bytes: bytes),
            pos: Int64(pos),
            resolveLength: resolveLength.map { fn in { ref in fn(ref).map(Int64.init) } },
            skipStreamData: skipStreamData
        )
    }

    private static func isWhite(_ b: UInt8) -> Bool {
        b == 0x00 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D || b == 0x20
    }

    private static func isDelimiter(_ b: UInt8) -> Bool {
        b == UInt8(ascii: "(") || b == UInt8(ascii: ")") ||
        b == UInt8(ascii: "<") || b == UInt8(ascii: ">") ||
        b == UInt8(ascii: "[") || b == UInt8(ascii: "]") ||
        b == UInt8(ascii: "{") || b == UInt8(ascii: "}") ||
        b == UInt8(ascii: "/") || b == UInt8(ascii: "%")
    }

    public func skipWhitespace() {
        while pos < source.count {
            let b = source.byte(at: pos)
            if Self.isWhite(b) {
                pos += 1
            } else if b == UInt8(ascii: "%") {
                while pos < source.count {
                    let c = source.byte(at: pos)
                    if c == 0x0A || c == 0x0D { break }
                    pos += 1
                }
            } else {
                break
            }
        }
    }

    private func matchKeyword(_ kw: String) -> Bool {
        skipWhitespace()
        let kb = Array(kw.utf8)
        guard pos + Int64(kb.count) <= source.count else { return false }
        for i in 0..<kb.count where source.byte(at: pos + Int64(i)) != kb[i] { return false }
        let after = pos + Int64(kb.count)
        if after < source.count {
            let ab = source.byte(at: after)
            if !Self.isWhite(ab) && !Self.isDelimiter(ab) { return false }
        }
        pos = after
        return true
    }

    public func parseValue(maxDepth: Int = 32) -> PDFValue? {
        guard maxDepth > 0 else { return nil }
        skipWhitespace()
        guard pos < source.count else { return nil }
        let b = source.byte(at: pos)

        // 间接引用 N G R
        if b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") {
            let save = pos
            if let n1 = readInteger() {
                skipWhitespace()
                if pos < source.count {
                    let nb = source.byte(at: pos)
                    if nb >= UInt8(ascii: "0"), nb <= UInt8(ascii: "9"), let n2 = readInteger() {
                        skipWhitespace()
                        if matchKeyword("R") {
                            return .ref(PDFIndirectRef(n1, n2))
                        }
                    }
                }
            }
            pos = save
            guard let num = readNumber() else { return nil }
            return num
        }

        if b == UInt8(ascii: "/") {
            return .name(readName())
        }
        if b == UInt8(ascii: "(") {
            return readLiteralString()
        }
        if b == UInt8(ascii: "<") {
            if pos + 1 < source.count && source.byte(at: pos + 1) == UInt8(ascii: "<") {
                return readDictionary(maxDepth: maxDepth - 1)
            }
            return readHexString()
        }
        if b == UInt8(ascii: "[") {
            pos += 1
            var items: [PDFValue] = []
            while true {
                skipWhitespace()
                if pos >= source.count { break }
                if source.byte(at: pos) == UInt8(ascii: "]") { pos += 1; break }
                if let v = parseValue(maxDepth: maxDepth - 1) {
                    items.append(v)
                } else {
                    pos += 1
                }
            }
            return .array(items)
        }
        if matchKeyword("true") { return .bool(true) }
        if matchKeyword("false") { return .bool(false) }
        if matchKeyword("null") { return .null }

        if b == UInt8(ascii: "-") || b == UInt8(ascii: "+") || b == UInt8(ascii: ".") {
            if let num = readNumber() { return num }
        }
        return nil
    }

    private func readNumber() -> PDFValue? {
        let start = pos
        if pos < source.count {
            let b0 = source.byte(at: pos)
            if b0 == UInt8(ascii: "-") || b0 == UInt8(ascii: "+") { pos += 1 }
        }
        var hasDigit = false
        var hasDot = false
        while pos < source.count {
            let c = source.byte(at: pos)
            if c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") {
                hasDigit = true; pos += 1
            } else if c == UInt8(ascii: ".") && !hasDot {
                hasDot = true; pos += 1
            } else {
                break
            }
        }
        guard hasDigit else { pos = start; return nil }
        let s = String(decoding: source.readBytes(offset: start, length: Int(pos - start)), as: UTF8.self)
        if hasDot { return Double(s).map { .real($0) } }
        if let iv = Int(s) { return .integer(iv) }
        return Double(s).map { .real($0) }
    }

    private func readInteger() -> Int? {
        let start = pos
        var negative = false
        if pos < source.count {
            let b0 = source.byte(at: pos)
            if b0 == UInt8(ascii: "-") { negative = true; pos += 1 }
            else if b0 == UInt8(ascii: "+") { pos += 1 }
        }
        var hasDigit = false
        var n = 0
        while pos < source.count {
            let c = source.byte(at: pos)
            guard c >= UInt8(ascii: "0"), c <= UInt8(ascii: "9") else { break }
            hasDigit = true
            let digit = Int(c - UInt8(ascii: "0"))
            let (mul, ov1) = n.multipliedReportingOverflow(by: 10)
            if ov1 { pos = start; return nil }
            let (next, ov2) = negative ? mul.subtractingReportingOverflow(digit) : mul.addingReportingOverflow(digit)
            if ov2 { pos = start; return nil }
            n = next
            pos += 1
        }
        guard hasDigit else { pos = start; return nil }
        return n
    }

    private func readName() -> String {
        pos += 1 // skip '/'
        var out = [UInt8]()
        while pos < source.count {
            let b = source.byte(at: pos)
            if Self.isWhite(b) || Self.isDelimiter(b) { break }
            if b == UInt8(ascii: "#"), pos + 2 < source.count,
               let hi = hexVal(source.byte(at: pos + 1)), let lo = hexVal(source.byte(at: pos + 2)) {
                out.append(UInt8(hi * 16 + lo))
                pos += 3
            } else {
                out.append(b)
                pos += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func readLiteralString() -> PDFValue {
        pos += 1 // '('
        var depth = 1
        var raw = [UInt8]()
        while pos < source.count && depth > 0 {
            let b = source.byte(at: pos)
            pos += 1
            if b == UInt8(ascii: "\\") {
                guard pos < source.count else { break }
                let esc = source.byte(at: pos)
                pos += 1
                switch esc {
                case UInt8(ascii: "n"): raw.append(0x0A)
                case UInt8(ascii: "r"): raw.append(0x0D)
                case UInt8(ascii: "t"): raw.append(0x09)
                case UInt8(ascii: "b"): raw.append(0x08)
                case UInt8(ascii: "f"): raw.append(0x0C)
                case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "\\"): raw.append(esc)
                case 0x0D:
                    if pos < source.count && source.byte(at: pos) == 0x0A { pos += 1 }
                case 0x0A:
                    break
                default:
                    if esc >= UInt8(ascii: "0"), esc <= UInt8(ascii: "7") {
                        var v = Int(esc - UInt8(ascii: "0"))
                        for _ in 0..<2 {
                            if pos < source.count {
                                let d = source.byte(at: pos)
                                if d >= UInt8(ascii: "0"), d <= UInt8(ascii: "7") {
                                    v = v * 8 + Int(d - UInt8(ascii: "0"))
                                    pos += 1
                                } else { break }
                            }
                        }
                        raw.append(UInt8(v & 0xFF))
                    } else {
                        raw.append(esc)
                    }
                }
            } else if b == UInt8(ascii: "(") {
                depth += 1; raw.append(b)
            } else if b == UInt8(ascii: ")") {
                depth -= 1
                if depth > 0 { raw.append(b) }
            } else {
                raw.append(b)
            }
        }
        return .string(Self.decodePDFString(raw), hex: false)
    }

    private func readHexString() -> PDFValue {
        pos += 1 // '<'
        var nibbles: [UInt8] = []
        while pos < source.count {
            let b = source.byte(at: pos)
            if b == UInt8(ascii: ">") { pos += 1; break }
            if let h = hexVal(b) { nibbles.append(UInt8(h)) }
            pos += 1
        }
        if nibbles.count % 2 == 1 { nibbles.append(0) }
        var raw = [UInt8]()
        raw.reserveCapacity(nibbles.count / 2)
        for i in stride(from: 0, to: nibbles.count, by: 2) {
            raw.append(UInt8(nibbles[i] * 16 + nibbles[i + 1]))
        }
        return .hexData(Data(raw))
    }

    static func decodePDFString(_ raw: [UInt8]) -> String {
        if raw.count >= 2 && raw[0] == 0xFE && raw[1] == 0xFF {
            var units: [UInt16] = []
            var i = 2
            while i + 1 < raw.count {
                units.append(UInt16(raw[i]) << 8 | UInt16(raw[i + 1]))
                i += 2
            }
            return String(decoding: units, as: UTF16.self)
        }
        // Latin1 回退（避免 UTF-8 多字节解码失败丢失字节）
        return String(decoding: raw.map { UInt32($0) }, as: UTF32.self)
    }

    private func readDictionary(maxDepth: Int) -> PDFValue? {
        pos += 2 // '<<'
        var dict: [String: PDFValue] = [:]
        while true {
            skipWhitespace()
            if pos >= source.count { break }
            if source.byte(at: pos) == UInt8(ascii: ">"), pos + 1 < source.count, source.byte(at: pos + 1) == UInt8(ascii: ">") {
                pos += 2
                break
            }
            guard source.byte(at: pos) == UInt8(ascii: "/"), case .name(let key) = parseValue(maxDepth: maxDepth - 1) else {
                pos += 1
                continue
            }
            let val = parseValue(maxDepth: maxDepth - 1) ?? .null
            dict[key] = val
        }
        if skipStreamData {
            return .dictionary(dict)
        }
        // 检查流
        skipWhitespace()
        if matchKeyword("stream") {
            // stream 后紧跟 \r\n 或 \n（或 \r）
            if pos < source.count && source.byte(at: pos) == 0x0D { pos += 1 }
            if pos < source.count && source.byte(at: pos) == 0x0A { pos += 1 }
            let streamStart = pos
            let streamEnd: Int64
            let resolvedLength: Int64? = {
                guard let lenVal = dict["Length"] else { return nil }
                if let direct = lenVal.asInt { return Int64(direct) }
                if case .ref(let r) = lenVal, let fn = resolveLength { return fn(r) }
                return nil
            }()
            if let len = resolvedLength, len >= 0, streamStart + len <= source.count {
                streamEnd = streamStart + len
                pos = streamEnd
                skipWhitespace()
                _ = matchKeyword("endstream")
            } else {
                // 无可靠 Length 时向后找 endstream，并剥离紧邻 endstream 前的单个 EOL（\r\n、\n 或 \r）
                let marker = Array("endstream".utf8)
                var idx = streamStart
                var found: Int64?
                let chunkSize = 64 * 1024
                while idx + Int64(marker.count) <= source.count {
                    let readLen = Int(min(Int64(chunkSize + marker.count), source.count - idx))
                    let chunk = source.readBytes(offset: idx, length: readLen)
                    if chunk.count < marker.count { break }
                    let searchEnd = chunk.count - marker.count
                    for cIdx in 0...searchEnd {
                        if chunk[cIdx] == marker[0] {
                            var ok = true
                            for j in 1..<marker.count where chunk[cIdx + j] != marker[j] { ok = false; break }
                            if ok { found = idx + Int64(cIdx); break }
                        }
                    }
                    if found != nil { break }
                    if idx + Int64(readLen) >= source.count { break }
                    idx += Int64(chunkSize)
                }
                guard let endIdx = found else {
                    let lenRem = source.count - streamStart
                    if source.isFileBacked && lenRem > Self.streamSliceThreshold {
                        return .streamSlice(dict: dict, fileOffset: streamStart, length: lenRem)
                    }
                    return .stream(dict: dict, data: source.readData(offset: streamStart, length: lenRem), compressed: false)
                }
                var actualEnd = endIdx
                if actualEnd > streamStart && source.byte(at: actualEnd - 1) == 0x0A {
                    actualEnd -= 1
                    if actualEnd > streamStart && source.byte(at: actualEnd - 1) == 0x0D {
                        actualEnd -= 1
                    }
                } else if actualEnd > streamStart && source.byte(at: actualEnd - 1) == 0x0D {
                    actualEnd -= 1
                }
                streamEnd = actualEnd
                pos = endIdx + Int64(marker.count)
            }
            let payloadLen = max(0, streamEnd - streamStart)
            if source.isFileBacked && payloadLen > Self.streamSliceThreshold {
                return .streamSlice(dict: dict, fileOffset: streamStart, length: payloadLen)
            }
            let payload = source.readData(offset: streamStart, length: payloadLen)
            // 原文件流始终保留原始编码字节与 Filter / DecodeParms（compressed=false），
            // 序列化时仅按实际字节数刷新 /Length，绝不重压缩旧流或丢失解码参数。
            return .stream(dict: dict, data: payload, compressed: false)
        }
        return .dictionary(dict)
    }

    private func hexVal(_ b: UInt8) -> Int? {
        switch b {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return Int(b - UInt8(ascii: "0"))
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return Int(b - UInt8(ascii: "A")) + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return Int(b - UInt8(ascii: "a")) + 10
        default: return nil
        }
    }

    public static func inflateFlateData(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return Data() }
        func streamInflate(_ arr: [UInt8]) -> Data? {
            guard !arr.isEmpty else { return Data() }
            let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            defer { dummy.deallocate() }
            var stream = compression_stream(
                dst_ptr: dummy, dst_size: 0,
                src_ptr: dummy, src_size: 0,
                state: nil
            )
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                return nil
            }
            defer { compression_stream_destroy(&stream) }

            let chunkSize = 65536
            let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
            defer { dstBuf.deallocate() }
            var out = Data()

            return arr.withUnsafeBufferPointer { srcBuf -> Data? in
                guard let base = srcBuf.baseAddress else { return nil }
                stream.src_ptr = base
                stream.src_size = arr.count
                while true {
                    stream.dst_ptr = dstBuf
                    stream.dst_size = chunkSize
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 {
                        out.append(dstBuf, count: produced)
                    }
                    switch status {
                    case COMPRESSION_STATUS_OK:
                        if produced == 0 && stream.src_size == 0 {
                            return nil
                        }
                    case COMPRESSION_STATUS_END:
                        return out
                    default:
                        return nil
                    }
                }
            }
        }
        let isZlib = bytes.count >= 2 && (bytes[0] & 0x0F) == 8 && ((Int(bytes[0]) << 8 | Int(bytes[1])) % 31 == 0)
        if isZlib {
            let hasDict = (bytes[1] & 0x20) != 0
            let headerLen = hasDict ? 6 : 2
            if bytes.count >= headerLen + 4, let d = streamInflate(Array(bytes[headerLen..<(bytes.count - 4)])) { return d }
            if bytes.count > headerLen, let d = streamInflate(Array(bytes[headerLen...])) { return d }
        }
        return streamInflate(bytes)
    }
}

// MARK: - 交叉引用表读取与增量更新器

public enum PDFIncrementalError: LocalizedError {
    case invalidPDF(String)
    case encryptedUnsupported
    case objectNotFound(Int)
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .invalidPDF(let m): return "PDF 结构解析失败：\(m)"
        case .encryptedUnsupported: return "该 PDF 已加密，暂不支持直接增量写入（请先解密后再添加富媒体）。"
        case .objectNotFound(let n): return "找不到 PDF 对象 #\(n)"
        case .writeFailed: return "PDF 写入失败"
        }
    }
}

/// 轻量 PDF 增量更新器：
/// - 读取原文件 xref（同时兼容 classic xref 表、xref stream、ObjStm 对象流、Prev 链与混合引用 /XRefStm）；
/// - 增量更新不改动原文件任何字节，只把被修改对象的新版本和新增对象追加在文件末尾，
///   因此书签（Outlines）、表单（AcroForm）、批注、元数据、Tagged PDF 结构 100% 原样保留。
public final class PDFIncrementalUpdater {
    public private(set) var originalData: Data
    public private(set) var originalURL: URL?
    private let source: PDFByteSource
    public private(set) var rootRef: PDFIndirectRef
    public private(set) var infoRef: PDFIndirectRef?
    public private(set) var size: Int
    public private(set) var prevXRefOffset: Int64
    private var latestXRefIsStream: Bool = false
    public private(set) var trailerExtras: [String: PDFValue]

    /// 缓存读取到的最新对象体（objNum -> body；nil 表示已删除）
    private var cache: [Int: PDFValue?] = [:]
    private var cacheResolved = Set<Int>()
    private var objectOffsets: [Int: (offset: Int64, gen: Int)] = [:]
    private var objStmLocations: [Int: (stmNum: Int, index: Int)] = [:]
    /// 增量更新中新写入的对象（对象号 -> 新版本体；null 表示删除）
    public private(set) var modifiedObjects: [Int: PDFValue] = [:]
    private var newObjects: [Int: PDFValue] = [:]
    public private(set) var nextObjectNumber: Int
    private var resolvingLengthRefs = Set<Int>()

    private enum XRefEntry {
        case free(gen: Int)
        case inUse(offset: Int64, gen: Int)
        case compressed(stmObjNum: Int, index: Int)
    }

    private struct PredictorParams {
        let predictor: Int
        let colors: Int
        let bitsPerComponent: Int
        let columns: Int
    }

    public convenience init(data: Data) throws {
        try self.init(source: MemoryPDFByteSource(data: data), originalData: data, originalURL: nil)
    }

    /// 以流式只读文件描述符打开任意大小 PDF（零内存拷贝，支持多 GB 视频 PDF）。
    public convenience init(url: URL) throws {
        let src = try FilePDFByteSource(url: url)
        try self.init(source: src, originalData: Data(), originalURL: url)
    }

    private init(source: PDFByteSource, originalData: Data, originalURL: URL?) throws {
        self.source = source
        self.originalData = originalData
        self.originalURL = originalURL
        self.rootRef = PDFIndirectRef(1, 0)
        self.infoRef = nil
        self.size = 2
        self.prevXRefOffset = 0
        self.trailerExtras = [:]
        self.nextObjectNumber = 2

        let headBytes = source.readData(offset: 0, length: min(1024, source.count))
        guard source.count > 16, headBytes.range(of: Data("%PDF-".utf8)) != nil else {
            throw PDFIncrementalError.invalidPDF("缺少 %PDF- 文件头")
        }
        // 从文件尾部扫描 startxref（最多倒查 1MB，兜底扫描全文件以兼容带超长尾注的文件）
        let needle = Array("startxref".utf8)
        guard let sx = source.findLastOccurrence(of: needle, maxScanBytes: 1024 * 1024)
            ?? source.findLastOccurrence(of: needle, maxScanBytes: 0) else {
            throw PDFIncrementalError.invalidPDF("未找到 startxref")
        }
        let p2 = PDFByteParser(source: source, pos: sx + 9)
        p2.skipWhitespace()
        var digitBytes: [UInt8] = []
        var dPos = p2.pos
        while dPos < source.count && digitBytes.count < 24 {
            let b = source.byte(at: dPos)
            guard b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") else { break }
            digitBytes.append(b)
            dPos += 1
        }
        guard let offNum = Int64(String(decoding: digitBytes, as: UTF8.self)) else {
            throw PDFIncrementalError.invalidPDF("startxref 偏移非法")
        }
        var latestTrailer: [String: PDFValue] = [:]
        try loadXRefChain(startOffset: offNum, isInitial: true, latestTrailer: &latestTrailer)
        // 先检查加密标记，再解析 /Root（加密 PDF 的 /Root 可能位于加密 ObjStm 中）
        if latestTrailer["Encrypt"] != nil {
            throw PDFIncrementalError.encryptedUnsupported
        }
        guard let rootVal = latestTrailer["Root"] else {
            throw PDFIncrementalError.invalidPDF("未找到 /Root")
        }
        let resolvedRoot = resolveObjectValue(rootVal)
        guard let rDict = resolvedRoot?.asDictionary else {
            throw PDFIncrementalError.invalidPDF("/Root 不是字典")
        }
        if rDict["Encrypt"] != nil {
            throw PDFIncrementalError.encryptedUnsupported
        }
        self.rootRef = Self.extractRef(rootVal) ?? PDFIndirectRef(self.findCatalogObjectNumber(fallback: 1))
        if let info = Self.extractRef(latestTrailer["Info"]) {
            self.infoRef = info
        }
        self.trailerExtras = latestTrailer
        let maxKnown = max(objectOffsets.keys.max() ?? 1, objStmLocations.keys.max() ?? 1)
        let sizeVal = latestTrailer["Size"]?.asInt ?? (maxKnown + 1)
        self.size = max(sizeVal, maxKnown + 1)
        self.nextObjectNumber = self.size
    }

    private func resolveObjectValue(_ val: PDFValue) -> PDFValue? {
        if case .ref(let r) = val {
            return object(r.number) ?? val
        }
        return val
    }

    private static func extractRef(_ v: PDFValue?) -> PDFIndirectRef? {
        if case .ref(let r) = v { return r }
        return nil
    }

    private func findCatalogObjectNumber(fallback: Int) -> Int {
        for (num, entry) in objectOffsets.sorted(by: { $0.key < $1.key }) {
            if let d = parseIndirectObjectHeaderDict(at: entry.offset), d["Type"]?.asName == "Catalog" {
                return num
            }
        }
        return fallback
    }

    private func resolveMap() -> [PDFIndirectRef: PDFValue] {
        var m: [PDFIndirectRef: PDFValue] = [:]
        for (k, v) in modifiedObjects { m[PDFIndirectRef(k)] = v }
        return m
    }

    private static func findLastOccurrence(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        var i = haystack.count - needle.count
        while i >= 0 {
            if haystack[i] == needle[0] {
                var ok = true
                for j in 1..<needle.count where haystack[i + j] != needle[j] { ok = false; break }
                if ok { return i }
            }
            if i == 0 { break }
            i -= 1
        }
        return nil
    }

    // MARK: xref 链读取

    private func loadXRefChain(startOffset: Int64, isInitial: Bool, latestTrailer: inout [String: PDFValue]) throws {
        var visited = Set<Int64>()
        var seenObjects = Set<Int>()
        var current: Int64? = startOffset
        var firstSection = true

        func mergeEntries(_ sectionEntries: [Int: XRefEntry]) {
            for (num, entry) in sectionEntries where !seenObjects.contains(num) {
                seenObjects.insert(num)
                switch entry {
                case .free:
                    // 最新段中已删除（free / type 0）的对象记入 seenObjects，禁止被更旧的 /Prev 或 ObjStm 复活
                    break
                case .inUse(let off, let gen):
                    if off > 0 { objectOffsets[num] = (off, gen) }
                case .compressed(let stmObjNum, let indexInStm):
                    objStmLocations[num] = (stmObjNum, indexInStm)
                }
            }
        }

        while let off = current, off > 0, off < source.count, !visited.contains(off) {
            visited.insert(off)
            let p = PDFByteParser(source: source, pos: off)
            p.skipWhitespace()
            // 判断 classic xref 还是 xref stream（N G obj << /Type /XRef ... >> stream）
            let tag = p.pos + 4 <= source.count ? source.readBytes(offset: p.pos, length: 4) : []
            let isClassic = tag == [UInt8(ascii: "x"), UInt8(ascii: "r"), UInt8(ascii: "e"), UInt8(ascii: "f")]

            var trailerDict: [String: PDFValue] = [:]
            var mainEntries: [Int: XRefEntry] = [:]

            if isClassic {
                trailerDict = try readClassicXRefSection(from: p.pos, entries: &mainEntries)
            } else {
                trailerDict = try readXRefStreamSection(at: p.pos, entries: &mainEntries)
            }

            if firstSection {
                // 最新段的 trailer 优先（Root/Info/ID/Encrypt 等）
                latestTrailer = trailerDict
                prevXRefOffset = p.pos
                latestXRefIsStream = !isClassic
                firstSection = false
            } else {
                // 从 /Prev 段继承最新段缺失的 Root/Info/ID/Encrypt
                for key in ["Root", "Info", "ID", "Encrypt"] {
                    if latestTrailer[key] == nil, let v = trailerDict[key] {
                        latestTrailer[key] = v
                    }
                }
            }

            // 先合并主交叉引用段，再合并混合 /XRefStm，避免 /XRefStm 覆盖主 classic xref 已有条目
            mergeEntries(mainEntries)

            if let xrefStm = trailerDict["XRefStm"]?.asInt, xrefStm > 0 {
                var hybridEntries: [Int: XRefEntry] = [:]
                if let _ = try? readXRefStreamSection(at: Int64(xrefStm), entries: &hybridEntries) {
                    mergeEntries(hybridEntries)
                }
            }

            current = trailerDict["Prev"]?.asInt.map(Int64.init)
            _ = isInitial
        }

        if latestTrailer["Encrypt"] != nil {
            throw PDFIncrementalError.encryptedUnsupported
        }

        // 若仍有 Root/Info 在 ObjStm 中未找到，扫描直接对象里的 ObjStm 展开兜底（同时尊重已删除对象 seenObjects）
        try expandUnresolvedObjectStreams(seenObjects: seenObjects)
        if latestTrailer["Root"] == nil {
            for (num, _) in objectOffsets.sorted(by: { $0.key < $1.key }) {
                if let d = parseIndirectObjectHeaderDict(at: objectOffsets[num]!.offset),
                   d["Type"]?.asName == "Catalog" {
                    latestTrailer["Root"] = .ref(PDFIndirectRef(num))
                    rootRef = PDFIndirectRef(num)
                    break
                }
            }
        }
    }

    private func readClassicXRefSection(from offset: Int64, entries: inout [Int: XRefEntry]) throws -> [String: PDFValue] {
        let p = PDFByteParser(source: source, pos: offset + 4)
        while true {
            p.skipWhitespace()
            if p.pos >= source.count { break }
            // trailer 关键字？
            if p.pos + 7 <= source.count, String(decoding: source.readBytes(offset: p.pos, length: 7), as: UTF8.self) == "trailer" {
                p.pos += 7
                guard case .dictionary(let dict) = p.parseValue() else {
                    throw PDFIncrementalError.invalidPDF("trailer 字典解析失败")
                }
                return dict
            }
            guard let firstObj = p.parseValue()?.asInt, let count = p.parseValue()?.asInt, count >= 0 else {
                throw PDFIncrementalError.invalidPDF("xref 子段头非法")
            }
            for i in 0..<count {
                p.skipWhitespace()
                let num = firstObj + i
                var lineBytes: [UInt8] = []
                while p.pos < source.count {
                    let b = source.byte(at: p.pos)
                    if b == 0x0A || b == 0x0D { break }
                    lineBytes.append(b)
                    p.pos += 1
                }
                let line = String(decoding: lineBytes, as: UTF8.self)
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                if parts.count >= 3, let off = Int64(parts[0]), let gen = Int(parts[1]) {
                    if parts[2].hasPrefix("n") && off > 0 {
                        entries[num] = .inUse(offset: off, gen: gen)
                    } else {
                        entries[num] = .free(gen: gen)
                    }
                }
                if p.pos < source.count && source.byte(at: p.pos) == 0x0D { p.pos += 1 }
                if p.pos < source.count && source.byte(at: p.pos) == 0x0A { p.pos += 1 }
            }
        }
        throw PDFIncrementalError.invalidPDF("xref 未找到 trailer")
    }

    private func readXRefStreamSection(at offset: Int64, entries: inout [Int: XRefEntry]) throws -> [String: PDFValue] {
        guard let obj = parseIndirectObject(at: offset) else {
            throw PDFIncrementalError.invalidPDF("xref stream 对象解析失败")
        }
        let dict: [String: PDFValue]
        let streamData: Data
        switch obj {
        case .stream(let d, let raw, _):
            dict = d; streamData = raw
        case .streamSlice(let d, let off, let len):
            dict = d; streamData = source.readData(offset: off, length: len)
        default:
            throw PDFIncrementalError.invalidPDF("xref stream 对象解析失败")
        }
        let data: Data
        if dict["Filter"] != nil {
            guard let decoded = decodedStreamData(dict: dict, rawData: streamData) else {
                throw PDFIncrementalError.invalidPDF("xref stream 解码失败")
            }
            data = decoded
        } else {
            data = streamData
        }
        let b = [UInt8](data)
        guard let wArr = dict["W"]?.asArray?.compactMap({ $0.asInt }), wArr.count >= 3 else {
            throw PDFIncrementalError.invalidPDF("xref stream 缺少 /W")
        }
        let indexArr: [Int]
        if let idx = dict["Index"]?.asArray?.compactMap({ $0.asInt }), !idx.isEmpty {
            indexArr = idx
        } else {
            let sz = dict["Size"]?.asInt ?? 0
            indexArr = [0, sz]
        }
        let w0 = wArr[0], w1 = wArr[1], w2 = wArr[2]
        var pos = 0
        func readField64(_ width: Int, defaultVal: Int64) -> Int64 {
            guard width > 0 else { return defaultVal }
            guard pos + width <= b.count else { return 0 }
            var v: UInt64 = 0
            for i in 0..<width { v = (v << 8) | UInt64(b[pos + i]) }
            pos += width
            return Int64(bitPattern: v)
        }
        var i = 0
        while i + 1 < indexArr.count {
            let startObj = indexArr[i]
            let count = indexArr[i + 1]
            i += 2
            guard count >= 0 else { break }
            for k in 0..<count {
                let num = startObj + k
                let type = Int(readField64(w0, defaultVal: 1))
                let f2 = readField64(w1, defaultVal: 0)
                let f3 = Int(readField64(w2, defaultVal: 0))
                switch type {
                case 0:
                    entries[num] = .free(gen: f3)
                case 1:
                    entries[num] = f2 > 0 ? .inUse(offset: f2, gen: f3) : .free(gen: f3)
                case 2:
                    entries[num] = .compressed(stmObjNum: Int(f2), index: f3)
                default:
                    break
                }
            }
        }
        return dict
    }

    private func resolveIndirectValue(_ val: PDFValue?) -> PDFValue? {
        guard var cur = val else { return nil }
        for _ in 0..<16 {
            if case .ref(let r) = cur, let next = resolvedObject(r.number) {
                cur = next
            } else {
                break
            }
        }
        return cur
    }

    private func decodedStreamData(dict: [String: PDFValue], rawData: Data) -> Data? {
        guard let rawFilter = dict["Filter"] else { return rawData }
        let filter = resolveIndirectValue(rawFilter)
        let names: [String]
        if let n = filter?.asName {
            names = [n]
        } else if let arr = filter?.asArray {
            names = arr.compactMap { resolveIndirectValue($0)?.asName }
        } else {
            return nil
        }
        var cur = rawData
        for (idx, name) in names.enumerated() {
            switch name {
            case "FlateDecode":
                guard let inf = PDFByteParser.inflateFlateData(cur) else { return nil }
                cur = inf
                if let predictor = predictorParams(dict: dict, index: idx, filterCount: names.count) {
                    cur = applyPredictorDecode(cur, params: predictor)
                }
            case "ASCII85Decode":
                var out = [UInt8]()
                var group: [UInt8] = []
                for b in cur {
                    if b == UInt8(ascii: "~") { break }
                    if b <= 32 { continue }
                    if b == UInt8(ascii: "z") && group.isEmpty {
                        out.append(contentsOf: [0, 0, 0, 0]); continue
                    }
                    guard b >= UInt8(ascii: "!") && b <= UInt8(ascii: "u") else { continue }
                    group.append(b - UInt8(ascii: "!"))
                    if group.count == 5 {
                        var val: UInt64 = 0
                        for g in group { val = val * 85 + UInt64(g) }
                        out.append(UInt8((val >> 24) & 0xFF))
                        out.append(UInt8((val >> 16) & 0xFF))
                        out.append(UInt8((val >> 8) & 0xFF))
                        out.append(UInt8(val & 0xFF))
                        group.removeAll(keepingCapacity: true)
                    }
                }
                if !group.isEmpty {
                    let cnt = group.count
                    while group.count < 5 { group.append(84) }
                    var val: UInt64 = 0
                    for g in group { val = val * 85 + UInt64(g) }
                    let full = [UInt8((val >> 24) & 0xFF), UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF)]
                    out.append(contentsOf: full.prefix(cnt - 1))
                }
                cur = Data(out)
            case "ASCIIHexDecode":
                var out = [UInt8]()
                var nibbles: [UInt8] = []
                for byte in cur {
                    if byte == UInt8(ascii: ">") { break }
                    let c = Character(UnicodeScalar(byte))
                    if let h = Int(String(c), radix: 16) { nibbles.append(UInt8(h)) }
                }
                if nibbles.count % 2 == 1 { nibbles.append(0) }
                for i in stride(from: 0, to: nibbles.count, by: 2) { out.append(nibbles[i] * 16 + nibbles[i + 1]) }
                cur = Data(out)
            default:
                return nil
            }
        }
        return cur
    }

    private func predictorParams(dict: [String: PDFValue], index: Int, filterCount: Int) -> PredictorParams? {
        let dp = resolveIndirectValue(dict["DecodeParms"])
        var d: [String: PDFValue]?
        if let sub = dp?.asDictionary {
            d = sub
        } else if let arr = dp?.asArray, arr.count > index {
            d = resolveIndirectValue(arr[index])?.asDictionary
        }
        guard let params = d, let pred = params["Predictor"]?.asInt, pred > 1 else { return nil }
        let colors = max(1, params["Colors"]?.asInt ?? 1)
        let bpc = max(1, params["BitsPerComponent"]?.asInt ?? 8)
        let cols = max(1, params["Columns"]?.asInt ?? 1)
        return PredictorParams(predictor: pred, colors: colors, bitsPerComponent: bpc, columns: cols)
    }

    private func applyPredictorDecode(_ data: Data, params: PredictorParams) -> Data {
        let pred = params.predictor
        let bytesPerPixel = max(1, (params.colors * params.bitsPerComponent + 7) / 8)
        let rowBytes = max(1, (params.columns * params.colors * params.bitsPerComponent + 7) / 8)
        let b = [UInt8](data)
        var out = [UInt8]()
        if pred >= 10 {
            // PNG 预测器：每行以 1 字节 filter 类型开头
            let stride = rowBytes + 1
            var i = 0
            while i + 1 <= b.count {
                let end = min(b.count, i + stride)
                if end - i < 2 { break }
                let filterType = Int(b[i])
                var row = Array(b[(i + 1)..<end])
                i += stride
                let prev = out.count >= rowBytes ? Array(out[(out.count - rowBytes)..<out.count]) : [UInt8](repeating: 0, count: rowBytes)
                for j in 0..<row.count {
                    let left = j >= bytesPerPixel ? Int(row[j - bytesPerPixel]) : 0
                    let up = Int(prev[j])
                    let upLeft = j >= bytesPerPixel ? Int(prev[j - bytesPerPixel]) : 0
                    switch filterType {
                    case 0: break
                    case 1: row[j] = UInt8((Int(row[j]) + left) & 0xFF)
                    case 2: row[j] = UInt8((Int(row[j]) + up) & 0xFF)
                    case 3: row[j] = UInt8((Int(row[j]) + ((left + up) / 2)) & 0xFF)
                    case 4:
                        let p = left + up - upLeft
                        let pa = abs(p - left), pb = abs(p - up), pc = abs(p - upLeft)
                        let pr = (pa <= pb && pa <= pc) ? left : (pb <= pc ? up : upLeft)
                        row[j] = UInt8((Int(row[j]) + pr) & 0xFF)
                    default: break
                    }
                }
                out.append(contentsOf: row)
            }
            return Data(out)
        } else if pred == 2 {
            // TIFF 预测器（8bit 分量水平差分）
            var i = 0
            while i + rowBytes <= b.count {
                var row = Array(b[i..<(i + rowBytes)])
                i += rowBytes
                for j in bytesPerPixel..<row.count {
                    row[j] = UInt8((Int(row[j]) + Int(row[j - bytesPerPixel])) & 0xFF)
                }
                out.append(contentsOf: row)
            }
            if b.count > i { out.append(contentsOf: b[i...]) }
            return Data(out)
        }
        return data
    }

    private var expandedObjectStreams: [Int: [Int: PDFValue]] = [:]

    private func loadObjectStream(_ stmNum: Int) -> [Int: PDFValue]? {
        if let cached = expandedObjectStreams[stmNum] { return cached }
        guard let obj = rawDirectObject(num: stmNum) else { return nil }
        let dict: [String: PDFValue]
        let data: Data
        switch obj {
        case .stream(let d, let raw, _): dict = d; data = raw
        case .streamSlice(let d, let off, let len): dict = d; data = source.readData(offset: off, length: len)
        default: return nil
        }
        guard let raw = decodedStreamData(dict: dict, rawData: data) else { return nil }
        let b = [UInt8](raw)
        guard let n = dict["N"]?.asInt, let first = dict["First"]?.asInt, n > 0, first >= 0, first <= b.count else { return nil }
        let header = String(decoding: b[0..<first], as: UTF8.self)
        let nums = header.split(whereSeparator: { $0.isWhitespace }).compactMap { Int($0) }
        guard nums.count >= n * 2 else { return nil }
        var result: [Int: PDFValue] = [:]
        for idx in 0..<n {
            let objNum = nums[idx * 2]
            let start = first + nums[idx * 2 + 1]
            let end = idx + 1 < n ? first + nums[(idx + 1) * 2 + 1] : b.count
            guard start >= first, end >= start, end <= b.count else { continue }
            let parser = PDFByteParser(bytes: Array(b[start..<end]), pos: 0)
            if let val = parser.parseValue() {
                result[objNum] = val
            }
        }
        expandedObjectStreams[stmNum] = result
        return result
    }

    private func expandUnresolvedObjectStreams(seenObjects: Set<Int>) throws {
        // 找到直接对象中的 /ObjStm（仅解析字典头，不拷贝无关大流载荷）
        var directNums = objectOffsets.filter { $0.value.offset > 0 }.map { $0.key }
        directNums.sort()
        for num in directNums {
            guard let entry = objectOffsets[num], entry.offset > 0,
                  let dict = parseIndirectObjectHeaderDict(at: entry.offset),
                  dict["Type"]?.asName == "ObjStm" else { continue }
            if expandedObjectStreams[num] == nil {
                _ = loadObjectStream(num)
            }
            if let entries = expandedObjectStreams[num] {
                for (objNum, _) in entries where !seenObjects.contains(objNum) && objectOffsets[objNum] == nil && objStmLocations[objNum] == nil {
                    objStmLocations[objNum] = (num, 0)
                }
            }
        }
    }

    // MARK: 对象读取

    private func resolveIndirectLength(_ ref: PDFIndirectRef) -> Int64? {
        guard !resolvingLengthRefs.contains(ref.number) else { return nil }
        resolvingLengthRefs.insert(ref.number)
        defer { resolvingLengthRefs.remove(ref.number) }
        return object(ref.number)?.asInt.map(Int64.init)
    }

    private func parseIndirectObjectHeaderDict(at offset: Int64) -> [String: PDFValue]? {
        guard offset >= 0, offset < source.count else { return nil }
        let p = PDFByteParser(source: source, pos: offset, skipStreamData: true)
        p.skipWhitespace()
        guard p.parseValue()?.asInt != nil else { return nil }
        guard p.parseValue()?.asInt != nil else { return nil }
        p.skipWhitespace()
        guard p.pos + 3 <= source.count,
              source.readBytes(offset: p.pos, length: 3) == [UInt8(ascii: "o"), UInt8(ascii: "b"), UInt8(ascii: "j")] else { return nil }
        p.pos += 3
        return p.parseValue()?.asDictionary
    }

    private func parseIndirectObject(at offset: Int64) -> PDFValue? {
        guard offset >= 0, offset < source.count else { return nil }
        let p = PDFByteParser(source: source, pos: offset, resolveLength: { [weak self] ref in
            self?.resolveIndirectLength(ref)
        })
        p.skipWhitespace()
        guard p.parseValue()?.asInt != nil else { return nil }
        guard let g = p.parseValue()?.asInt else { return nil }
        _ = g
        p.skipWhitespace()
        guard p.pos + 3 <= source.count,
              source.readBytes(offset: p.pos, length: 3) == [UInt8(ascii: "o"), UInt8(ascii: "b"), UInt8(ascii: "j")] else { return nil }
        p.pos += 3
        return p.parseValue()
    }

    private func rawDirectObject(num: Int) -> PDFValue? {
        guard let entry = objectOffsets[num], entry.offset > 0 else { return nil }
        return parseIndirectObject(at: entry.offset)
    }

    public func object(_ num: Int) -> PDFValue? {
        if let mod = modifiedObjects[num] { return mod }
        if let added = newObjects[num] { return added }
        if cacheResolved.contains(num) { return cache[num] ?? nil }
        cacheResolved.insert(num)
        if let loc = objStmLocations[num] {
            let val = loadObjectStream(loc.stmNum)?[num]
            cache[num] = val
            return val
        }
        guard let entry = objectOffsets[num], entry.offset > 0 else { return nil }
        let val = parseIndirectObject(at: entry.offset)
        cache[num] = val
        return val
    }

    /// 读取流对象的原始字节长度（不触发磁盘载荷读取）。
    public func streamByteLength(_ num: Int) -> Int64? {
        guard let obj = object(num) else { return nil }
        switch obj {
        case .stream(let d, let data, _):
            if let sz = d["Params"]?.asDictionary?["Size"]?.asInt { return Int64(sz) }
            return Int64(data.count)
        case .streamSlice(let d, _, let len):
            if let sz = d["Params"]?.asDictionary?["Size"]?.asInt { return Int64(sz) }
            return len
        case .fileStream(let d, let url, _):
            if let sz = d["Params"]?.asDictionary?["Size"]?.asInt { return Int64(sz) }
            return ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value
        default:
            return nil
        }
    }

    /// 读取一个流对象解码后的原始字节（支持无 Filter、FlateDecode、ASCIIHexDecode、ASCII85Decode）。
    public func decodedStreamBytes(_ num: Int) -> Data? {
        guard let obj = object(num) else { return nil }
        switch obj {
        case .stream(let dict, let raw, _):
            return decodedStreamData(dict: dict, rawData: raw)
        case .streamSlice(let dict, let off, let len):
            let raw = source.readData(offset: off, length: len)
            return decodedStreamData(dict: dict, rawData: raw)
        case .fileStream(let dict, let url, _):
            guard let raw = try? Data(contentsOf: url) else { return nil }
            return decodedStreamData(dict: dict, rawData: raw)
        default:
            return nil
        }
    }

    /// 流式导出解码后的流对象到目标文件（针对无 Filter 的大视频流零内存峰值，支持任意 GB 级视频）。
    public func copyDecodedStream(_ num: Int, to outputURL: URL) throws -> Bool {
        guard let obj = object(num) else { return false }
        let fm = FileManager.default
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = outputURL.deletingLastPathComponent().appendingPathComponent(".gerbee-ext-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        fm.createFile(atPath: tmp.path, contents: nil)
        let writer = try FileHandle(forWritingTo: tmp)
        var closeNeeded = true
        defer { if closeNeeded { try? writer.close() } }

        switch obj {
        case .streamSlice(let dict, let off, let len):
            let hasFilter: Bool = {
                guard let rf = dict["Filter"] else { return false }
                let f = resolveIndirectValue(rf)
                if f == nil { return false }
                if case .null = f! { return false }
                return true
            }()
            if !hasFilter {
                try source.copyRange(offset: off, length: len, to: writer)
            } else {
                guard let decoded = decodedStreamBytes(num) else { return false }
                try writer.write(contentsOf: decoded)
            }
        case .stream(let dict, let raw, _):
            let data = decodedStreamData(dict: dict, rawData: raw) ?? raw
            try writer.write(contentsOf: data)
        case .fileStream(_, let url, _):
            closeNeeded = false
            try? writer.close()
            try? fm.removeItem(at: tmp)
            if fm.fileExists(atPath: outputURL.path) { try? fm.removeItem(at: outputURL) }
            try fm.copyItem(at: url, to: outputURL)
            return true
        default:
            return false
        }
        closeNeeded = false
        try writer.close()
        if fm.fileExists(atPath: outputURL.path) {
            _ = try fm.replaceItemAt(outputURL, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: outputURL)
        }
        return true
    }

    public func resolvedObject(_ num: Int) -> PDFValue? {
        var cur = object(num)
        for _ in 0..<16 {
            if case .ref(let r) = cur {
                cur = object(r.number)
            } else {
                break
            }
        }
        return cur
    }

    public func resolvedRefDictionary(_ ref: PDFIndirectRef) -> [String: PDFValue]? {
        resolvedObject(ref.number)?.asDictionary
    }

    /// 所有页面对象引用（按页面顺序）
    public func pageReferences() -> [PDFIndirectRef] {
        guard let catalog = resolvedObject(rootRef.number)?.asDictionary,
              let pagesVal = catalog["Pages"] else { return [] }
        var result: [PDFIndirectRef] = []
        func walk(_ node: PDFValue, depth: Int) {
            guard depth < 64 else { return }
            if case .ref(let r) = node {
                guard let dict = resolvedObject(r.number)?.asDictionary else { return }
                let type = dict["Type"]?.asName
                if type == "Pages" || dict["Kids"] != nil {
                    if let kids = resolveArray(dict["Kids"]) {
                        for kid in kids { walk(kid, depth: depth + 1) }
                    }
                } else {
                    result.append(r)
                }
            } else if let dict = node.asDictionary {
                if dict["Type"]?.asName == "Pages", let kids = resolveArray(dict["Kids"]) {
                    for kid in kids { walk(kid, depth: depth + 1) }
                }
            }
        }
        walk(pagesVal, depth: 0)
        return result
    }

    private func resolveArray(_ v: PDFValue?) -> [PDFValue]? {
        guard let v else { return nil }
        if let arr = v.asArray { return arr }
        if case .ref(let r) = v { return object(r.number)?.asArray }
        return nil
    }

    /// 读取页面字典的可继承属性（沿 /Parent 链向上查找）。
    public func inheritedPageValue(pageRef: PDFIndirectRef, key: String) -> PDFValue? {
        var cur: PDFIndirectRef? = pageRef
        for _ in 0..<32 {
            guard let c = cur, let dict = resolvedObject(c.number)?.asDictionary else { return nil }
            if let v = dict[key] { return v }
            if case .ref(let parent) = dict["Parent"] { cur = parent } else { cur = nil }
        }
        return nil
    }

    // MARK: 写入 / 修改对象

    @discardableResult
    public func addObject(_ value: PDFValue) -> PDFIndirectRef {
        let ref = PDFIndirectRef(nextObjectNumber, 0)
        nextObjectNumber += 1
        newObjects[ref.number] = value
        return ref
    }

    public func setObject(_ num: Int, _ value: PDFValue) {
        modifiedObjects[num] = value
        cache[num] = value
    }

    /// 更新字典中的若干键（保留其它所有原有键）。若字典在 ObjStm 中，同样支持提升为普通间接对象重写。
    public func updateDictionary(_ ref: PDFIndirectRef, updates: [String: PDFValue?]) {
        var dict = resolvedObject(ref.number)?.asDictionary ?? [:]
        for (k, v) in updates {
            if let v { dict[k] = v } else { dict.removeValue(forKey: k) }
        }
        setObject(ref.number, .dictionary(dict))
    }

    /// 更新页面 `/Annots` 数组（移除指定引用或追加新引用），保留原有批注顺序。
    public func setPageAnnotations(pageRef: PDFIndirectRef, remove: Set<PDFIndirectRef> = [], append: [PDFValue] = []) {
        guard var pageDict = resolvedObject(pageRef.number)?.asDictionary else { return }
        let removeNums = Set(remove.map(\.number))
        var items: [PDFValue] = []
        if let annots = resolveArray(pageDict["Annots"]) {
            for item in annots {
                if case .ref(let r) = item {
                    if !removeNums.contains(r.number) { items.append(item) }
                } else {
                    items.append(item)
                }
            }
        }
        items.append(contentsOf: append)
        pageDict["Annots"] = .array(items)
        // 若原 /Annots 是间接数组对象，直接内联写入 page 字典（合法且更清晰）
        setObject(pageRef.number, .dictionary(pageDict))
    }

    public func serializedObjectData(_ value: PDFValue) -> Data {
        PDFValueSerializer.serializeObjectData(value)
    }

    private static func parsePDFVersion(_ s: String) -> (Int, Int)? {
        let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count >= 2, let maj = Int(parts[0]), let min = Int(parts[1]) else { return nil }
        return (maj, min)
    }

    private func headerPDFVersion() -> (Int, Int)? {
        let prefix = source.readData(offset: 0, length: min(1024, source.count))
        guard let range = prefix.range(of: Data("%PDF-".utf8)) else { return nil }
        let start = range.upperBound
        var end = start
        while end < prefix.count && end - start < 16 {
            let b = prefix[end]
            if (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")) || b == UInt8(ascii: ".") {
                end += 1
            } else {
                break
            }
        }
        let verStr = String(decoding: prefix[start..<end], as: UTF8.self)
        return Self.parsePDFVersion(verStr)
    }

    /// 流式生成增量更新后的完整 PDF 到 outputURL（APFS CoW 复制 + 4MB 分块追加 + 64 位偏移，支持多 GB 视频 PDF）。
    @discardableResult
    public func writeIncremental(outputURL: URL, newVersion: String? = nil) throws -> Data {
        let fm = FileManager.default
        let outDir = outputURL.deletingLastPathComponent()
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        let tmpURL = outDir.appendingPathComponent(".gerbee-inc-\(UUID().uuidString).pdf")
        defer { try? fm.removeItem(at: tmpURL) }

        do {
            if let origURL = originalURL, fm.fileExists(atPath: origURL.path) {
                // APFS 上 copyItem 为瞬时写时复制（CoW），零额外内存/磁盘拷贝
                try fm.copyItem(at: origURL, to: tmpURL)
            } else {
                fm.createFile(atPath: tmpURL.path, contents: nil)
                let initHandle = try FileHandle(forWritingTo: tmpURL)
                try source.copyRange(offset: 0, length: source.count, to: initHandle)
                try initHandle.close()
            }

            let handle = try FileHandle(forUpdating: tmpURL)
            var currentPos = Int64(try handle.seekToEnd())
            let lastByte = source.count > 0 ? source.byte(at: source.count - 1) : 0x0A
            if lastByte != 0x0A && lastByte != 0x0D {
                try handle.write(contentsOf: Data([0x0A]))
                currentPos += 1
            }

            // 合并待写对象（修改的覆盖新建的同名号，一般不会重叠）
            var toWrite: [Int: PDFValue] = newObjects
            for (k, v) in modifiedObjects { toWrite[k] = v }

            // 仅在现有版本（文件头与 Catalog /Version 的较大值）低于目标版本时才提升 Catalog /Version，绝不降级 PDF 2.0
            if let ver = newVersion, !ver.isEmpty, let reqVer = Self.parsePDFVersion(ver) {
                var catDict = resolvedObject(rootRef.number)?.asDictionary ?? [:]
                let hdrVer = headerPDFVersion() ?? (1, 4)
                let catVer = catDict["Version"]?.asName.flatMap { Self.parsePDFVersion($0) }
                let curVer = catVer.map { $0 > hdrVer ? $0 : hdrVer } ?? hdrVer
                if curVer < reqVer {
                    catDict["Version"] = .name(ver)
                    toWrite[rootRef.number] = .dictionary(catDict)
                }
            }

            var allOffsets: [Int: Int64] = [:]
            let sortedNums = toWrite.keys.sorted()
            for num in sortedNums {
                guard let val = toWrite[num] else { continue }
                allOffsets[num] = currentPos
                let gen = objectOffsets[num]?.gen ?? 0
                try handle.write(contentsOf: Data("\(num) \(gen) obj\n".utf8))
                try PDFValueSerializer.writeObject(val, to: handle, source: source)
                try handle.write(contentsOf: Data("\nendobj\n".utf8))
                currentPos = Int64(try handle.offset())
            }

            // 写交叉引用子段：保持与原文件最新段同类型；仅在偏移超过 classic 10 位十进制上限 (>9.99GB) 时升级为 XRef stream (/W [1 8 2])。
            let maxObjNumFinal = max(nextObjectNumber - 1, (allOffsets.keys.max() ?? 0))
            let newSize = max(size, maxObjNumFinal + 1)
            size = newSize

            var trailerDict: [String: PDFValue] = [
                "Size": .integer(newSize),
                "Root": .ref(rootRef),
                "Prev": .integer(Int(prevXRefOffset))
            ]
            if let info = infoRef { trailerDict["Info"] = .ref(info) }
            if let id = trailerExtras["ID"] { trailerDict["ID"] = id }

            let xrefOffset = currentPos
            let maxAnyOffset = max(xrefOffset, allOffsets.values.max() ?? 0)
            let mustUseXRefStream = latestXRefIsStream || maxAnyOffset > 9_999_999_999
            if mustUseXRefStream {
                let xobjNum = nextObjectNumber
                nextObjectNumber += 1
                var offsetsMap: [Int: Int64] = allOffsets
                offsetsMap[xobjNum] = xrefOffset
                let allN = offsetsMap.keys.sorted()
                var idxArr: [PDFValue] = []
                var dedupPairs: [(Int, Int64)] = []
                var i = 0
                while i < allN.count {
                    let start = allN[i]
                    var end = start
                    while i + 1 < allN.count && allN[i + 1] == end + 1 { i += 1; end = allN[i] }
                    idxArr.append(.integer(start))
                    idxArr.append(.integer(end - start + 1))
                    for n in start...end { dedupPairs.append((n, offsetsMap[n]!)) }
                    i += 1
                }
                let maxOffVal = dedupPairs.map(\.1).max() ?? 0
                let wOffset = maxOffVal > Int64(UInt32.max) ? 8 : 4
                var payload = Data(capacity: dedupPairs.count * (1 + wOffset + 2))
                for (objNum, offVal) in dedupPairs {
                    payload.append(0x01)
                    let u64 = UInt64(max(0, offVal))
                    for shift in stride(from: (wOffset - 1) * 8, through: 0, by: -8) {
                        payload.append(UInt8((u64 >> shift) & 0xFF))
                    }
                    let gen = (objNum == xobjNum) ? 0 : (objectOffsets[objNum]?.gen ?? 0)
                    let g16 = UInt16(clamping: max(0, gen))
                    payload.append(UInt8((g16 >> 8) & 0xFF))
                    payload.append(UInt8(g16 & 0xFF))
                }
                trailerDict["Type"] = .name("XRef")
                trailerDict["Index"] = .array(idxArr)
                trailerDict["W"] = .array([.integer(1), .integer(wOffset), .integer(2)])
                size = max(size, xobjNum + 1)
                trailerDict["Size"] = .integer(size)
                try handle.write(contentsOf: Data("\(xobjNum) 0 obj\n".utf8))
                try PDFValueSerializer.writeObject(.stream(dict: trailerDict, data: payload, compressed: true), to: handle, source: nil)
                try handle.write(contentsOf: Data("\nendobj\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
            } else {
                var xrefStr = "xref\n"
                let nums = allOffsets.keys.sorted()
                if !nums.isEmpty {
                    var i = 0
                    while i < nums.count {
                        let start = nums[i]
                        var end = start
                        while i + 1 < nums.count && nums[i + 1] == end + 1 { i += 1; end = nums[i] }
                        xrefStr += "\(start) \(end - start + 1)\n"
                        for n in start...end {
                            let gen = min(65535, max(0, objectOffsets[n]?.gen ?? 0))
                            xrefStr += String(format: "%010lld %05d n \n", allOffsets[n]!, gen)
                        }
                        i += 1
                    }
                }
                try handle.write(contentsOf: Data(xrefStr.utf8))
                try handle.write(contentsOf: Data("trailer\n".utf8))
                try handle.write(contentsOf: Data(PDFValueSerializer.serialize(.dictionary(trailerDict)).utf8))
                try handle.write(contentsOf: Data("\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
            }

            try handle.close()
            if fm.fileExists(atPath: outputURL.path) {
                _ = try fm.replaceItemAt(outputURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: outputURL)
            }
            if !source.isFileBacked, let outSz = (try? fm.attributesOfItem(atPath: outputURL.path)[.size]) as? NSNumber, outSz.int64Value <= 64 * 1024 * 1024 {
                return (try? Data(contentsOf: outputURL)) ?? Data()
            }
            return Data()
        } catch {
            throw PDFIncrementalError.writeFailed
        }
    }
}
