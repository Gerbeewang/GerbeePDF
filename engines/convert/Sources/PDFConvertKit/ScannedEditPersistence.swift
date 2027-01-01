// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AppKit
import PDFCoreKit

/// 双端约定的当前扫描编辑状态。只保存当前文字/存活框，不保存原文、OCR 历史或已删除字符。
enum ScannedEditPersistence {
    static let pageKey = "GerbeeScanEditsV1"
    static let hiddenLayerKey = "GerbeeScanLayerV1"
    private static let legacyHiddenLayerKey = "GerbeeScanTextLayerV1"

    struct State: Codable {
        var version = 1
        var coordinateSpace = "display-top-left-points"
        var pageWidth: Double
        var pageHeight: Double
        var blocks: [Record]
    }

    struct Record: Codable {
        var id: String
        var text: String
        var bounds: [Double]
        /// UTF-16 每 code unit 一框；surrogate/组合字素重复其完整框。
        var charBounds: [[Double]]
        var baseline: Double
        var inkLeft: Double?
        var fontFamily: String
        var fontSize: Double
        var bold: Bool
        var italic: Bool
        var spacing: Double
        var color: [Double]
        /// 显示 top-left 坐标下顺时针弧度。
        var skew: Double
        var confidence: Float?
        var backgroundComplexity: Float
        var backgroundColor: [Double]?
    }

    static func storedBlocks(page: PDFPage, pageIndex: Int) throws -> [EditableTextBlock]? {
        guard let dictionary = page.pageRef?.dictionary else { return nil }
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dictionary, pageKey, &object) else { return nil }
        var string: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dictionary, pageKey, &string), let string,
              CGPDFStringGetLength(string) <= 16 * 1024 * 1024,
              let bytes = CGPDFStringGetBytePtr(string) else {
            throw PDFEngineError.unsupported("扫描编辑状态损坏，无法安全恢复原字坐标。请从原始 PDF 重新编辑。")
        }
        let data = Data(bytes: bytes, count: CGPDFStringGetLength(string))
        let state: State
        do { state = try JSONDecoder().decode(State.self, from: data) }
        catch { throw PDFEngineError.unsupported("无法读取扫描编辑状态，未回退为 OCR 以免复活已删除文字。") }
        let size = page.gerbeeDisplaySize
        guard state.version == 1, state.coordinateSpace == "display-top-left-points",
              state.pageWidth.isFinite, state.pageHeight.isFinite,
              abs(state.pageWidth - size.width) < 1, abs(state.pageHeight - size.height) < 1,
              state.blocks.count <= 100_000 else {
            throw PDFEngineError.unsupported("扫描编辑状态版本或页面尺寸不匹配，无法安全恢复逐字位置。")
        }
        var ids = Set<String>()
        return try state.blocks.map { record in
            guard ids.insert(record.id.lowercased()).inserted,
                  record.charBounds.count == record.text.utf16.count,
                  record.fontSize.isFinite, record.fontSize > 0, record.fontSize < 10_000,
                  record.baseline.isFinite, record.spacing.isFinite, record.skew.isFinite,
                  record.color.count >= 3, record.color.count <= 4, record.color.allSatisfy(\.isFinite),
                  record.backgroundComplexity.isFinite,
                  record.backgroundColor == nil || (record.backgroundColor!.count >= 3 && record.backgroundColor!.count <= 4 && record.backgroundColor!.allSatisfy(\.isFinite)),
                  let bounds = displayRect(record.bounds, pageHeight: size.height) else {
                throw PDFEngineError.unsupported("扫描编辑逐字坐标或样式损坏，未重新 OCR 已编辑区域。")
            }
            let unitRects = try record.charBounds.map { value -> CGRect in
                guard let rect = displayRect(value, pageHeight: size.height) else {
                    throw PDFEngineError.unsupported("扫描编辑字符框缺失，无法安全继续删除。")
                }
                return rect
            }
            let match = PDFFontMatcher.match(pdfFontName: record.fontFamily, sampleText: record.text, size: record.fontSize)
            let font = PDFFontMatcher.fontByApplyingTraits(fontName: match.matchedFontName, size: record.fontSize,
                                                           bold: record.bold, italic: record.italic)
            let color = record.color.map { CGFloat($0) }
            return EditableTextBlock(
                id: UUID(uuidString: record.id) ?? UUID(), pageIndex: pageIndex,
                originalText: record.text, editedText: record.text,
                originalBoundsDisplay: bounds, editedBoundsDisplay: bounds,
                originalPDFFontName: font.fontName, fontMatch: match, selectedFontName: font.fontName,
                originalFontSize: record.fontSize, fontSize: record.fontSize,
                originalColorRGBA: color, colorRGBA: color,
                backgroundColorRGBA: record.backgroundColor?.map { CGFloat($0) }, isNewBlock: false,
                isScannedBlock: true, ocrConfidence: record.confidence,
                originalBaselineDisplayY: size.height - record.baseline,
                characterSpacing: record.spacing, originalCharacterSpacing: record.spacing,
                skewAngleRadians: -record.skew, estimatedBackgroundComplexity: record.backgroundComplexity,
                erasePatchRectDisplay: ScannedTextEditSupport.erasePatchRect(for: bounds, pageSize: size),
                originalInkLeftDisplayX: record.inkLeft.map { CGFloat($0) }, ocrCharBoundsDisplay: unitRects
            )
        }
    }

    private static func displayRect(_ value: [Double], pageHeight: CGFloat) -> CGRect? {
        guard value.count == 4, value.allSatisfy(\.isFinite), value[2] > 0, value[3] > 0 else { return nil }
        return CGRect(x: value[0], y: pageHeight - value[1] - value[3], width: value[2], height: value[3])
    }

    private static func topLeftRect(_ rect: CGRect, pageHeight: CGFloat) -> [Double] {
        [Double(rect.minX), Double(pageHeight - rect.maxY), Double(rect.width), Double(rect.height)]
    }

    static func encodedState(blocks: [EditableTextBlock], pageSize: CGSize) throws -> PDFValue {
        let records = try blocks.filter(\.isScannedBlock).map { block -> Record in
            let text = block.isDeleted ? "" : block.editedText
            let currentRects = text.isEmpty ? [] : (block.preservesScannedPixels ? block.currentCharacterBoundsDisplay : ScannedTextEditSupport.drawnCharacterBounds(for: block))
            guard currentRects.count == text.count,
                  zip(text, currentRects).allSatisfy({ $0.0.isWhitespace || ScannedCharacterMap.validRect($0.1) }) else {
                throw PDFEngineError.invalidSelection("扫描文字缺少可靠的存活字符框，未保存可能重排的隐藏文字层。")
            }
            var unitRects: [[Double]] = []
            for (character, rect) in zip(text, currentRects) {
                // 空白字素没有墨迹时用它在原行中的空白框；绝不为非空白字虚构位置。
                let safe = ScannedCharacterMap.validRect(rect) ? rect : CGRect(x: block.editedBoundsDisplay.minX, y: block.editedBoundsDisplay.minY,
                                                                                 width: 0.1, height: max(0.1, block.editedBoundsDisplay.height))
                unitRects.append(contentsOf: repeatElement(topLeftRect(safe, pageHeight: pageSize.height), count: String(character).utf16.count))
            }
            var bounds = block.preservesScannedPixels ? block.originalBoundsDisplay : block.editedBoundsDisplay
            if !block.preservesScannedPixels {
                for rect in currentRects where ScannedCharacterMap.validRect(rect) { bounds = bounds.union(rect) }
            }
            let movedX = block.preservesScannedPixels ? 0 : block.editedBoundsDisplay.minX - block.originalBoundsDisplay.minX
            let movedY = block.preservesScannedPixels ? 0 : block.editedBoundsDisplay.minY - block.originalBoundsDisplay.minY
            let font = NSFont(name: block.selectedFontName, size: max(4, block.fontSize)) ?? NSFont.systemFont(ofSize: max(4, block.fontSize))
            let traits = NSFontManager.shared.traits(of: font)
            return Record(id: block.id.uuidString, text: text, bounds: topLeftRect(bounds, pageHeight: pageSize.height), charBounds: unitRects,
                          baseline: Double(pageSize.height - block.originalBaselineDisplayY - movedY),
                          inkLeft: Double((block.originalInkLeftDisplayX ?? block.originalBoundsDisplay.minX) + movedX),
                          fontFamily: block.selectedFontName, fontSize: Double(block.fontSize),
                          bold: traits.contains(.boldFontMask), italic: traits.contains(.italicFontMask),
                          spacing: Double(block.characterSpacing), color: block.colorRGBA.map { Double($0) },
                          skew: Double(-block.skewAngleRadians), confidence: block.ocrConfidence,
                          backgroundComplexity: block.estimatedBackgroundComplexity,
                          backgroundColor: block.backgroundColorRGBA?.map { Double($0) })
        }
        let state = State(pageWidth: pageSize.width, pageHeight: pageSize.height, blocks: records)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return .hexData(try encoder.encode(state))
    }

    /// 有元数据的扫描页不重新 OCR。遗留不可见层先从 native 提取副本隔离，避免覆盖真正的 OCR 原字框。
    static func nativeExtractionCopy(url: URL, pageIndex: Int, page: PDFPage, password: String?) throws -> URL? {
        guard page.pageRef?.dictionary != nil else { return nil }
        let cg = CGPDFDocument(url as CFURL)
        // 加密源先由调用方持有的已解锁 PDFPage 用 CGPDF 读取元数据；不能直接增量处理加密字节。
        if cg?.isEncrypted == true { return nil }
        let updater = try PDFIncrementalUpdater(url: url)
        let refs = updater.pageReferences()
        guard refs.indices.contains(pageIndex) else { throw PDFEngineError.invalidPageIndex(pageIndex) }
        let changed = try removeHiddenText(from: refs[pageIndex], updater: updater)
        guard changed else { return nil }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-scan-native-\(UUID().uuidString).pdf")
        do { _ = try updater.writeIncremental(outputURL: output) }
        catch { try? FileManager.default.removeItem(at: output); throw error }
        return output
    }

    /// 返回可直接增量更新的输入。解锁复制保留当前页的扫描状态，防止 PDFKit 丢自定义字典。
    static func editableInput(url: URL, document: PDFDocument, password: String?) throws -> URL? {
        guard let cg = CGPDFDocument(url as CFURL), cg.isEncrypted else { return nil }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-scan-unlocked-\(UUID().uuidString).pdf")
        let fresh = PDFDocument()
        var states: [Int: PDFValue] = [:]
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let copy = page.copy() as? PDFPage else {
                throw PDFEngineError.writeFailed("复制解锁扫描页面失败")
            }
            if let stored = try storedBlocks(page: page, pageIndex: index) {
                states[index] = try encodedState(blocks: stored, pageSize: page.gerbeeDisplaySize)
            }
            fresh.insert(copy, at: fresh.pageCount)
        }
        fresh.documentAttributes = document.documentAttributes
        guard fresh.write(to: temporary) else { throw PDFEngineError.writeFailed("创建解锁扫描副本失败") }
        do {
            if !states.isEmpty {
                let updater = try PDFIncrementalUpdater(url: temporary)
                let refs = updater.pageReferences()
                for (index, state) in states where refs.indices.contains(index) {
                    updater.updateDictionary(refs[index], updates: [pageKey: state])
                }
                _ = try updater.writeIncremental(outputURL: temporary)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        return temporary
    }

    static func resolve(_ value: PDFValue?, updater: PDFIncrementalUpdater) -> PDFValue? {
        guard var current = value else { return nil }
        for _ in 0..<32 {
            if case .ref(let ref) = current, let next = updater.object(ref.number) { current = next }
            else { return current }
        }
        return nil
    }

    static func contents(_ value: PDFValue?, updater: PDFIncrementalUpdater) throws -> [PDFValue] {
        guard let value else { return [] }
        guard let resolved = resolve(value, updater: updater) else { throw PDFEngineError.unsupported("无法解析页面内容流，未修改扫描文字。") }
        if let array = resolved.asArray { return try array.flatMap { try contents($0, updater: updater) } }
        guard resolved.isStream else { throw PDFEngineError.unsupported("页面内容不是可靠的 PDF stream，未修改扫描文字。") }
        return [value]
    }

    static func isOwnedHiddenLayer(_ dictionary: [String: PDFValue]) -> Bool {
        dictionary[hiddenLayerKey]?.asBool == true || dictionary[legacyHiddenLayerKey]?.asBool == true
    }

    /// 只移除本应用专用 hidden stream 与明确处于 Tr=3 的文字显示操作；保留所有可见 native/path/image。
    @discardableResult
    static func removeHiddenText(from pageRef: PDFIndirectRef, updater: PDFIncrementalUpdater) throws -> Bool {
        guard let dictionary = updater.resolvedRefDictionary(pageRef) else { throw PDFEngineError.invalidSelection("扫描页对象缺失") }
        let items = try contents(dictionary["Contents"], updater: updater)
        var kept: [PDFValue] = []
        var changed = false
        let sanitizer = ScannedPDFHiddenTextSanitizer(updater: updater)
        var resources = resolve(updater.inheritedPageValue(pageRef: pageRef, key: "Resources"), updater: updater)?.asDictionary ?? [:]
        for item in items {
            guard let stream = resolve(item, updater: updater), let dict = stream.asDictionary else { continue }
            if isOwnedHiddenLayer(dict) {
                changed = true
                continue
            }
            let cleaned = try sanitizer.sanitizeStream(item, resources: resources)
            resources = sanitizer.sanitizedResources
            if let cleaned {
                kept.append(.ref(updater.addObject(cleaned)))
                changed = true
            } else { kept.append(item) }
        }
        if changed { updater.updateDictionary(pageRef, updates: ["Contents": .array(kept), "Resources": .dictionary(resources)]) }
        return changed
    }

    /// 导入 CoreGraphics 创建的一页叠层为 Form XObject，引用重编号、原资源不覆盖。
    static func appendOverlay(_ data: Data, to pageRef: PDFIndirectRef, page: PDFPage,
                              hidden: Bool, updater: PDFIncrementalUpdater) throws {
        let source = try PDFIncrementalUpdater(data: data)
        guard let sourceRef = source.pageReferences().first,
              let sourcePage = source.resolvedRefDictionary(sourceRef) else {
            throw PDFEngineError.writeFailed("扫描编辑叠层解析失败")
        }
        var imported: [PDFIndirectRef: PDFIndirectRef] = [:]
        func copy(_ value: PDFValue, depth: Int = 0) throws -> PDFValue {
            guard depth < 64 else { throw PDFEngineError.unsupported("扫描编辑叠层资源递归过深") }
            switch value {
            case .ref(let ref):
                if let existing = imported[ref] { return .ref(existing) }
                guard let object = source.object(ref.number) else { throw PDFEngineError.writeFailed("扫描编辑字体/图像资源缺失") }
                let newRef = updater.addObject(.null)
                imported[ref] = newRef
                updater.setObject(newRef.number, try copy(object, depth: depth + 1))
                return .ref(newRef)
            case .array(let array): return .array(try array.map { try copy($0, depth: depth + 1) })
            case .dictionary(let dictionary): return .dictionary(try dictionary.mapValues { try copy($0, depth: depth + 1) })
            case .stream(let dictionary, let bytes, let compressed):
                var copied = try dictionary.mapValues { try copy($0, depth: depth + 1) }
                copied.removeValue(forKey: "Length")
                return .stream(dict: copied, data: bytes, compressed: compressed)
            case .fileStream, .streamSlice:
                throw PDFEngineError.unsupported("扫描编辑叠层过大，未写入")
            default: return value
            }
        }
        var bytes = Data()
        for item in try contents(sourcePage["Contents"], updater: source) {
            guard case .ref(let ref) = item, let decoded = source.decodedStreamBytes(ref.number) else {
                throw PDFEngineError.writeFailed("无法解码扫描编辑叠层")
            }
            bytes.append(decoded)
            bytes.append(10)
        }
        let size = page.gerbeeDisplaySize
        let formResources = try source.inheritedPageValue(pageRef: sourceRef, key: "Resources").map { try copy($0) } ?? .dictionary([:])
        let form = updater.addObject(.stream(dict: [
            "Type": .name("XObject"), "Subtype": .name("Form"), "FormType": .integer(1),
            "BBox": .array([.integer(0), .integer(0), .real(size.width), .real(size.height)]),
            "Resources": formResources,
        ], data: bytes, compressed: true))
        var resources = resolve(updater.inheritedPageValue(pageRef: pageRef, key: "Resources"), updater: updater)?.asDictionary ?? [:]
        var xobjects = resolve(resources["XObject"], updater: updater)?.asDictionary ?? [:]
        let name = "GerbeeScan" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        xobjects[name] = .ref(form)
        resources["XObject"] = .dictionary(xobjects)
        // 叠层以显示左下坐标创建，写入原页时逆变换回来；原 /Rotate、MediaBox、注释与页面树完全不变。
        let inverse = page.transform(for: .mediaBox).inverted()
        func number(_ value: CGFloat) -> String { PDFValueSerializer.serialize(.real(Double(value))) }
        let command = "q\n\(number(inverse.a)) \(number(inverse.b)) \(number(inverse.c)) \(number(inverse.d)) \(number(inverse.tx)) \(number(inverse.ty)) cm\n/\(name) Do\nQ\n"
        let dictionary: [String: PDFValue] = hidden ? [hiddenLayerKey: .bool(true)] : [:]
        let stream = updater.addObject(.stream(dict: dictionary, data: Data(command.utf8), compressed: true))
        var pageDictionary = updater.resolvedRefDictionary(pageRef) ?? [:]
        var pageContents = try contents(pageDictionary["Contents"], updater: updater)
        pageContents.append(.ref(stream))
        pageDictionary["Resources"] = .dictionary(resources)
        pageDictionary["Contents"] = .array(pageContents)
        updater.setObject(pageRef.number, .dictionary(pageDictionary))
    }
}
