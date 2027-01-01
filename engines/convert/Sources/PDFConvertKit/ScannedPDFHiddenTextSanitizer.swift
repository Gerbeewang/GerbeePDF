// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit

/// 内容流词法级隔离：只去掉明确 Tr=3 的文字 show 操作，不按几何区域删除原生可见字。
/// 嵌套 Form 按调用点 copy-on-write；未知编码、嵌套循环、内联图像等无法证明安全时明确报错。
final class ScannedPDFHiddenTextSanitizer {
    private let updater: PDFIncrementalUpdater
    private var renderingMode = 0
    private var explicitMode = false
    private var states: [(Int, Bool)] = []
    private var activeForms = Set<Int>()
    private var textObjectHasHiddenShow = false
    private var textObjectHasVisibleShow = false
    private(set) var sanitizedResources: [String: PDFValue] = [:]
    private(set) var didModifyNestedStreams = false
    private(set) var hasTextOperations = false

    init(updater: PDFIncrementalUpdater) { self.updater = updater }

    func sanitizeStream(_ value: PDFValue, resources: [String: PDFValue]) throws -> PDFValue? {
        guard let stream = ScannedEditPersistence.resolve(value, updater: updater), var dictionary = stream.asDictionary else {
            throw failure("无法读取内容流")
        }
        let data: Data
        if case .ref(let ref) = value, let decoded = updater.decodedStreamBytes(ref.number) { data = decoded }
        else if case .stream(let dict, let bytes, _) = stream, dict["Filter"] == nil { data = bytes }
        else { throw failure("不支持该内容流编码，不能安全隔离旧隐藏文字") }
        var resources = resources
        let cleaned = try sanitize(data, resources: &resources)
        sanitizedResources = resources
        guard let cleaned else { return nil }
        dictionary.removeValue(forKey: "Filter")
        dictionary.removeValue(forKey: "DecodeParms")
        dictionary.removeValue(forKey: "Length")
        if dictionary["Subtype"]?.asName == "Form" { dictionary["Resources"] = .dictionary(resources) }
        return .stream(dict: dictionary, data: cleaned, compressed: true)
    }

    private func failure(_ message: String) -> PDFEngineError {
        .unsupported(message + "；为避免误删可见原字，未应用扫描编辑。请使用不含旧隐藏文字层的原始扫描 PDF。")
    }

    private struct Token {
        var range: Range<Int>
        var word: String?
        var name: String?
    }

    private func sanitize(_ data: Data, resources: inout [String: PDFValue]) throws -> Data? {
        let bytes = Array(data)
        var cursor = 0
        var operands: [Token] = []
        var cuts: [(Range<Int>, Data)] = []
        while let token = try nextToken(bytes, cursor: &cursor) {
            guard let word = token.word else { operands.append(token); continue }
            let start = operands.first?.range.lowerBound ?? token.range.lowerBound
            switch word {
            case "BI":
                // 不用正则/盲找 EI 穿过任意二进制数据。调用方得到清晰的安全拒绝。
                throw failure("页面包含内联图像，无法可靠分离其后旧隐藏文字")
            case "BT":
                textObjectHasHiddenShow = false
                textObjectHasVisibleShow = false
            case "ET":
                if textObjectHasHiddenShow && textObjectHasVisibleShow {
                    throw failure("同一文本对象混用了隐藏字与可见字，移除后会改变可见字的位置")
                }
            case "Tr":
                guard let operand = operands.last,
                      let mode = Int(String(decoding: bytes[operand.range], as: UTF8.self)), (0...7).contains(mode) else {
                    throw failure("文字渲染模式无效")
                }
                renderingMode = mode
                explicitMode = true
            case "q": states.append((renderingMode, explicitMode))
            case "Q":
                guard let state = states.popLast() else { throw failure("页面图形状态不配对") }
                renderingMode = state.0
                explicitMode = state.1
            case "Tj", "TJ", "'", "\"":
                hasTextOperations = true
                if renderingMode == 3 { textObjectHasHiddenShow = true }
                else { textObjectHasVisibleShow = true }
                if textObjectHasHiddenShow && textObjectHasVisibleShow {
                    throw failure("同一文本对象混用了隐藏字与可见字，移除后会改变可见字的位置")
                }
                if renderingMode == 3 {
                    // 明确的渲染模式，而不是透明色/小字号/框重叠猜测。
                    var replacement = Data("\n".utf8)
                    if word == "'" { replacement = Data("T*\n".utf8) }
                    if word == "\"" {
                        guard operands.count == 3 else { throw failure("隐藏文字操作数无效") }
                        let wordSpacing = String(decoding: bytes[operands[0].range], as: UTF8.self)
                        let characterSpacing = String(decoding: bytes[operands[1].range], as: UTF8.self)
                        guard Double(wordSpacing) != nil, Double(characterSpacing) != nil else { throw failure("隐藏文字间距无效") }
                        replacement = Data("\(wordSpacing) Tw \(characterSpacing) Tc T*\n".utf8)
                    }
                    cuts.append((start..<token.range.upperBound, replacement))
                }
            case "Do":
                guard let name = operands.last?.name,
                      var xobjects = ScannedEditPersistence.resolve(resources["XObject"], updater: updater)?.asDictionary,
                      let target = xobjects[name],
                      case .ref(let ref) = target,
                      let dictionary = updater.resolvedRefDictionary(ref), dictionary["Subtype"]?.asName == "Form" else { break }
                if ScannedEditPersistence.isOwnedHiddenLayer(dictionary) {
                    // 自有专用层可能使用 alpha=0 而不是 Tr=3，也可能嵌套在普通 Form 内。
                    cuts.append((start..<token.range.upperBound, Data("\n".utf8)))
                    operands.removeAll(keepingCapacity: true)
                    continue
                }
                guard activeForms.count < 32, !activeForms.contains(ref.number) else { throw failure("嵌套 Form XObject 循环") }
                let child = ScannedPDFHiddenTextSanitizer(updater: updater)
                child.activeForms = activeForms.union([ref.number])
                child.renderingMode = renderingMode
                child.explicitMode = false
                let childResources = ScannedEditPersistence.resolve(dictionary["Resources"], updater: updater)?.asDictionary ?? resources
                let cleaned = try child.sanitizeStream(target, resources: childResources)
                if let cleaned {
                    // 为这个调用点新增名字和 Form；不改原对象，也不重绑其它调用者共用的资源名。
                    let name = "GerbeeScanClean" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
                    xobjects[name] = .ref(updater.addObject(cleaned))
                    resources["XObject"] = .dictionary(xobjects)
                    cuts.append((start..<token.range.upperBound, Data("/\(name) Do\n".utf8)))
                    didModifyNestedStreams = true
                }
                hasTextOperations = hasTextOperations || child.hasTextOperations
            default: break
            }
            operands.removeAll(keepingCapacity: true)
        }
        guard !cuts.isEmpty else { return nil }
        var result = Data()
        var previous = 0
        for (range, replacement) in cuts {
            result.append(contentsOf: bytes[previous..<range.lowerBound])
            result.append(replacement)
            previous = range.upperBound
        }
        result.append(contentsOf: bytes[previous...])
        return result
    }

    private func nextToken(_ bytes: [UInt8], cursor: inout Int) throws -> Token? {
        func whitespace(_ b: UInt8) -> Bool { b == 0 || b == 9 || b == 10 || b == 12 || b == 13 || b == 32 }
        func delimiter(_ b: UInt8) -> Bool { whitespace(b) || [UInt8(40), 41, 60, 62, 91, 93, 123, 125, 47, 37].contains(b) }
        while cursor < bytes.count {
            if whitespace(bytes[cursor]) { cursor += 1 }
            else if bytes[cursor] == 37 { while cursor < bytes.count && bytes[cursor] != 10 && bytes[cursor] != 13 { cursor += 1 } }
            else { break }
        }
        guard cursor < bytes.count else { return nil }
        let start = cursor
        let first = bytes[cursor]
        if first == 40 {
            try skipLiteral(bytes, cursor: &cursor)
            return Token(range: start..<cursor)
        }
        if first == 91 || (first == 60 && cursor + 1 < bytes.count && bytes[cursor + 1] == 60) {
            let dictionary = first == 60
            cursor += dictionary ? 2 : 1
            while cursor < bytes.count {
                while cursor < bytes.count {
                    if whitespace(bytes[cursor]) { cursor += 1 }
                    else if bytes[cursor] == 37 {
                        while cursor < bytes.count && bytes[cursor] != 10 && bytes[cursor] != 13 { cursor += 1 }
                    } else { break }
                }
                guard cursor < bytes.count else { break }
                if dictionary, bytes[cursor] == 62, cursor + 1 < bytes.count, bytes[cursor + 1] == 62 {
                    cursor += 2
                    return Token(range: start..<cursor)
                }
                if !dictionary, bytes[cursor] == 93 { cursor += 1; return Token(range: start..<cursor) }
                guard try nextToken(bytes, cursor: &cursor) != nil else { break }
            }
            throw failure("内容流字符串或数组未闭合")
        }
        if first == 60 {
            cursor += 1
            while cursor < bytes.count && bytes[cursor] != 62 { cursor += 1 }
            guard cursor < bytes.count else { throw failure("十六进制字符串未闭合") }
            cursor += 1
            return Token(range: start..<cursor)
        }
        if first == 47 {
            cursor += 1
            while cursor < bytes.count && !delimiter(bytes[cursor]) { cursor += 1 }
            let parser = PDFByteParser(bytes: Array(bytes[start..<cursor]))
            return Token(range: start..<cursor, name: parser.parseValue()?.asName)
        }
        guard ![UInt8(41), 62, 93, 123, 125].contains(first) else { throw failure("内容流分隔符无效") }
        while cursor < bytes.count && !delimiter(bytes[cursor]) { cursor += 1 }
        guard cursor > start else { throw failure("无法识别内容流字节") }
        let word = String(decoding: bytes[start..<cursor], as: UTF8.self)
        if Double(word) != nil || word == "true" || word == "false" || word == "null" {
            return Token(range: start..<cursor)
        }
        return Token(range: start..<cursor, word: word)
    }

    private func skipLiteral(_ bytes: [UInt8], cursor: inout Int) throws {
        var depth = 1
        cursor += 1
        while cursor < bytes.count {
            let byte = bytes[cursor]
            cursor += 1
            if byte == 92 {
                if cursor < bytes.count { cursor += 1 }
            } else if byte == 40 { depth += 1 }
            else if byte == 41 {
                depth -= 1
                if depth == 0 { return }
            }
        }
        throw failure("内容流文字字符串未闭合")
    }
}
