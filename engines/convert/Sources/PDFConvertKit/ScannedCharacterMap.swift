// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics
import CoreText
import AppKit
import PDFCoreKit

/// 扫描草稿的字符身份与 UTF-16 选区转换。内部按扩展字素存身份，绝不从 AAA → AA 猜选中了哪个 A。
enum ScannedCharacterMap {
    static func utf16Ranges(of text: String) -> [NSRange] {
        var offset = 0
        return text.map { character in
            let length = String(character).utf16.count
            defer { offset += length }
            return NSRange(location: offset, length: length)
        }
    }

    /// 双端持久化按 UTF-16 code unit 重复框；Vision 与既有调用按 Character 给框。
    static func characterRects(_ rects: [CGRect], for text: String) -> [CGRect] {
        if rects.count == text.count { return rects }
        let ranges = utf16Ranges(of: text)
        guard rects.count == text.utf16.count else { return [] }
        return ranges.map { range in
            rects[range.location..<(range.location + range.length)].reduce(CGRect.null) { $0.union($1) }
        }
    }

    static func validRect(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.width > 0 && rect.height > 0
            && [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite)
    }

    /// 兼容旧 editedText 直接赋值。真实编辑路径始终由 replaceText 维护，不用这个推断。
    static func inferredRetainedIndices(original: String, edited: String) -> [Int]? {
        if edited == original { return Array(0..<original.count) }
        if edited.isEmpty { return [] }
        guard let deleted = ScannedTextEditSupport.pureDeletionRanges(original: original, edited: edited) else { return nil }
        let removed = Set(deleted.flatMap { Array($0) })
        return (0..<original.count).filter { !removed.contains($0) }
    }
}

extension EditableTextBlock {
    var hasUnchangedScannedGeometryAndStyle: Bool {
        abs(editedBoundsDisplay.minX - originalBoundsDisplay.minX) < 0.0001
            && abs(editedBoundsDisplay.minY - originalBoundsDisplay.minY) < 0.0001
            && abs(editedBoundsDisplay.width - originalBoundsDisplay.width) < 0.0001
            && abs(editedBoundsDisplay.height - originalBoundsDisplay.height) < 0.0001
            && (selectedFontName == originalPDFFontName || selectedFontName == fontMatch.matchedFontName)
            && abs(fontSize - originalFontSize) < 0.0001
            && abs(characterSpacing - originalCharacterSpacing) < 0.0001
            && abs(skewAngleRadians - originalSkewAngleRadians) < 0.0001
            && abs(originalBaselineDisplayY - originalBaselineForPixelPreservation) < 0.0001
            && originalInkLeftDisplayX == originalInkLeftForPixelPreservation
            && colorRGBA == originalColorRGBA
            && backgroundColorRGBA == originalBackgroundColorRGBA
    }

    /// nil 身份只出现在新增/替换的字符中，不能当成仍在原扫描图上的字。
    var effectiveOriginalCharacterMapping: [Int?] {
        if mappedEditedText == editedText, mappedOriginalCharacterIndices.count == editedText.count {
            return mappedOriginalCharacterIndices
        }
        if let inferred = ScannedCharacterMap.inferredRetainedIndices(original: originalText, edited: editedText) {
            return inferred.map { Optional($0) }
        }
        return Array(repeating: nil, count: editedText.count)
    }

    var retainedOriginalCharacterIndices: [Int]? {
        let mapping = effectiveOriginalCharacterMapping
        guard mapping.count == editedText.count, mapping.allSatisfy({ $0 != nil }) else { return nil }
        let indices = mapping.compactMap { $0 }
        let original = Array(originalText)
        var previous = -1
        for (character, index) in zip(editedText, indices) {
            guard index > previous, original.indices.contains(index), original[index] == character else { return nil }
            previous = index
        }
        return indices
    }

    /// 应用一次真实 UTF-16 编辑。range 两端必须是扩展字素边界；拒绝拆开 surrogate/组合音标/ZWJ 字符。
    /// 返回 false 时草稿保持原状，调用者可以不提交 NSTextView 的非法选区。
    @discardableResult
    public mutating func replaceText(inUTF16Range range: NSRange, with replacement: String) -> Bool {
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0,
              range.location <= editedText.utf16.count,
              range.length <= editedText.utf16.count - range.location else { return false }
        let ranges = ScannedCharacterMap.utf16Ranges(of: editedText)
        let starts = ranges.map(\.location) + [editedText.utf16.count]
        guard let first = starts.firstIndex(of: range.location),
              let end = starts.firstIndex(of: range.location + range.length) else { return false }
        if (editedText as NSString).substring(with: range).utf16.elementsEqual(replacement.utf16) { return true }
        var mapping = effectiveOriginalCharacterMapping
        mapping.replaceSubrange(first..<end, with: repeatElement(nil, count: replacement.count))
        let next = (editedText as NSString).replacingCharacters(in: range, with: replacement)
        editedText = next
        mappedEditedText = next
        // 插入组合音标可能与相邻字素合并，此时不冒用旧字符身份。
        mappedOriginalCharacterIndices = mapping.count == next.count ? mapping : Array(repeating: nil, count: next.count)
        return true
    }

    /// 还原此块：与编辑工作区的还原按钮共用。
    public mutating func restoreOriginal() {
        editedText = originalText
        mappedEditedText = originalText
        mappedOriginalCharacterIndices = (0..<originalText.count).map { Optional($0) }
        editedBoundsDisplay = originalBoundsDisplay
        selectedFontName = fontMatch.matchedFontName
        fontSize = originalFontSize
        colorRGBA = originalColorRGBA
        backgroundColorRGBA = originalBackgroundColorRGBA
        isDeleted = false
    }

    /// 当前文本逐扩展字素对应的 UTF-16 范围；与 currentCharacterBoundsDisplay 一一对应。
    public var currentCharacterUTF16Ranges: [NSRange] {
        ScannedCharacterMap.utf16Ranges(of: editedText)
    }

    /// 当前仍存活原字的显示框（左下原点、pt）；缺少可信框用 .null，不虚构均分的原扫描位置。
    public var currentCharacterBoundsDisplay: [CGRect] {
        guard !isDeleted else { return [] }
        return effectiveOriginalCharacterMapping.map { index in
            guard let index, ocrCharBoundsDisplay.indices.contains(index) else { return .null }
            let rect = ocrCharBoundsDisplay[index]
            return ScannedCharacterMap.validRect(rect) ? rect : .null
        }
    }

    public func characterBoundsDisplay(inUTF16Range range: NSRange) -> [CGRect] {
        guard range.location != NSNotFound, range.location >= 0, range.length > 0,
              range.location <= editedText.utf16.count,
              range.length <= editedText.utf16.count - range.location else { return [] }
        return zip(currentCharacterUTF16Ranges, currentCharacterBoundsDisplay).compactMap { candidate, rect in
            NSIntersectionRange(candidate, range).length > 0 && ScannedCharacterMap.validRect(rect) ? rect : nil
        }
    }

    /// 直接按当前原字位置命中光标，删除后留下的空隙不会令其余字符向左重排。
    public func nearestUTF16InsertionIndex(atDisplayPoint point: CGPoint) -> Int? {
        guard preservesScannedPixels, !isDeleted else { return nil }
        let bounds = currentCharacterBoundsDisplay
        let ranges = currentCharacterUTF16Ranges
        if editedText.isEmpty { return 0 }
        var best: (index: Int, distance: CGFloat)?
        for (range, rect) in zip(ranges, bounds) where ScannedCharacterMap.validRect(rect) {
            let baseline = originalBaselineDisplayY
                + tan(skewAngleRadians) * (rect.midX - (originalInkLeftDisplayX ?? originalBoundsDisplay.minX))
            for (x, index) in [(rect.minX, range.location), (rect.maxX, range.location + range.length)] {
                let distance = hypot(point.x - x, point.y - baseline)
                if best == nil || distance < best!.distance { best = (index, distance) }
            }
        }
        return best?.index
    }

    /// 严格定位本次被删除的原字符，任何非空字缺框都明确报错；空格无需生成擦除补丁。
    func validatedDeletionPatchRects(pageSize: CGSize) throws -> [CGRect] {
        guard isPureDeletionEdit else { return [] }
        guard let retained = isDeleted ? [] : retainedOriginalCharacterIndices else {
            throw PDFEngineError.invalidSelection("扫描文字缺少实际删除范围，请重新进入编辑后选择要删除的字符。")
        }
        let characters = Array(originalText)
        let keptSet = Set(retained)
        let deleted = characters.indices.filter { !keptSet.contains($0) && !characters[$0].isWhitespace }
        guard !deleted.isEmpty else { return [] }
        let pageRect = CGRect(origin: .zero, size: pageSize)
        for index in characters.indices where !characters[index].isWhitespace {
            guard ocrCharBoundsDisplay.indices.contains(index),
                  ScannedCharacterMap.validRect(ocrCharBoundsDisplay[index]),
                  pageRect.contains(ocrCharBoundsDisplay[index]) else {
                throw PDFEngineError.invalidSelection("扫描文字缺少可靠的逐字坐标，无法在保留其余原字的前提下删除；请重新识别该页或改用整行替换。")
            }
        }
        let keptRects = retained.filter { !characters[$0].isWhitespace }.map { ocrCharBoundsDisplay[$0] }
        var result: [CGRect] = []
        let pixel: CGFloat = 72 / ScannedTextEditSupport.patchDPI
        for index in deleted {
            let glyph = ocrCharBoundsDisplay[index]
            if keptRects.contains(where: { $0.intersects(glyph) && !$0.intersection(glyph).isEmpty }) {
                #if DEBUG
                print("[SCAN_GEOMETRY] text=\(originalText) deleted=\(index) glyph=\(glyph) kept=\(keptRects) all=\(ocrCharBoundsDisplay)")
                #endif
                throw PDFEngineError.invalidSelection("被删字与保留字的识别框重叠，无法安全局部擦除；请重新识别该页或改用整行替换。")
            }
            var rect = glyph.insetBy(dx: -0.7, dy: -1.0).intersection(pageRect)
            // 给图像/软掩膜的重采样外沿留出两个 300 DPI 源像素；只收掉字间空白，
            // 不越过被删字本身的墨迹框。回算补丁边界仍向内收齐，保留字零重采样。
            let samplingGuard = pixel * 2
            for kept in keptRects where rect.intersects(kept) {
                if kept.maxX <= glyph.minX {
                    let right = rect.maxX
                    rect.origin.x = max(rect.minX, min(glyph.minX, kept.maxX + samplingGuard))
                    rect.size.width = max(0, right - rect.minX)
                } else if kept.minX >= glyph.maxX {
                    rect.size.width = max(0, min(rect.maxX, max(glyph.maxX, kept.minX - samplingGuard)) - rect.minX)
                } else if kept.maxY <= glyph.minY {
                    let top = rect.maxY
                    rect.origin.y = max(rect.minY, min(glyph.minY, kept.maxY + samplingGuard))
                    rect.size.height = max(0, top - rect.minY)
                } else if kept.minY >= glyph.maxY {
                    rect.size.height = max(0, min(rect.maxY, max(glyph.maxY, kept.minY - samplingGuard)) - rect.minY)
                }
            }
            let left = ceil(rect.minX / pixel) * pixel
            let right = floor(rect.maxX / pixel) * pixel
            let bottom = pageSize.height - floor((pageSize.height - rect.minY) / pixel) * pixel
            let top = pageSize.height - ceil((pageSize.height - rect.maxY) / pixel) * pixel
            rect = CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
            guard ScannedCharacterMap.validRect(rect), rect.width >= pixel, rect.height >= pixel,
                  !keptRects.contains(where: { $0.intersects(rect) && !$0.intersection(rect).isEmpty }) else {
                throw PDFEngineError.invalidSelection("扫描删除区域过窄或与保留字符相交，无法安全擦除；未应用此次修改。")
            }
            result.append(rect)
        }
        return result
    }
}
