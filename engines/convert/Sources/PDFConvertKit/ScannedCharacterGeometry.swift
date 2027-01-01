// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics
import CoreText
import AppKit

/// Vision 有时为一个词内的每个字符返回同一个词框；旋转四边形转 AABB 也会产生小幅相交。
/// 只在真实墨迹投影存在可靠空白列时细分，找不到安全边界则保留原框供严格删除校验明确拒绝。
enum ScannedCharacterGeometry {
    static func refine(text: String, rects: [CGRect], canvas: ScannedTextEditSupport.BitmapCanvas,
                       pageSize: CGSize, fontName: String, fontSize: CGFloat) -> [CGRect] {
        let characters = Array(text)
        guard rects.count == characters.count else { return rects }
        var result = rects
        var index = 0
        while index < characters.count {
            if characters[index].isWhitespace { index += 1; continue }
            let start = index
            while index < characters.count && !characters[index].isWhitespace { index += 1 }
            let range = start..<index
            guard range.allSatisfy({ ScannedCharacterMap.validRect(rects[$0]) }) else { continue }
            let raw = range.map { rects[$0] }
            let word = String(characters[range])
            if let refined = split(word: word, raw: raw, canvas: canvas, pageSize: pageSize,
                                   fontName: fontName, fontSize: fontSize) {
                result.replaceSubrange(range, with: refined)
            }
        }
        return result
    }

    private struct Gap {
        let start: Int
        let end: Int
        var center: Double { Double(start + end) * 0.5 }
    }

    private static func split(word: String, raw: [CGRect], canvas: ScannedTextEditSupport.BitmapCanvas,
                              pageSize: CGSize, fontName: String, fontSize: CGFloat) -> [CGRect]? {
        let count = word.count
        guard count > 0, pageSize.width > 0, pageSize.height > 0 else { return nil }
        let scaleX = CGFloat(canvas.width) / pageSize.width
        let scaleY = CGFloat(canvas.height) / pageSize.height
        let union = raw.reduce(CGRect.null) { $0.union($1) }
        let x0 = max(0, Int(floor(union.minX * scaleX)) - 3)
        let x1 = min(canvas.width, Int(ceil(union.maxX * scaleX)) + 3)
        let y0 = max(0, Int(floor((pageSize.height - union.maxY) * scaleY)) - 3)
        let y1 = min(canvas.height, Int(ceil((pageSize.height - union.minY) * scaleY)) + 3)
        let width = x1 - x0, height = y1 - y0
        guard width >= count, height > 2, width * height < 16_000_000 else { return nil }
        func luminance(_ x: Int, _ y: Int) -> Int {
            let offset = (y0 + y) * canvas.bytesPerRow + (x0 + x) * 4
            return (Int(canvas.storage[offset]) * 299 + Int(canvas.storage[offset + 1]) * 587
                    + Int(canvas.storage[offset + 2]) * 114) / 1000
        }
        var samples: [Int] = []
        for y in stride(from: 0, to: height, by: max(1, height / 12)) {
            for x in stride(from: 0, to: width, by: max(1, width / 80)) { samples.append(luminance(x, y)) }
        }
        samples.sort()
        guard !samples.isEmpty else { return nil }
        let background = samples[samples.count * 4 / 5]
        let threshold = max(35, background - 42)
        let softThreshold = max(threshold, background - 16)
        var columns = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width where luminance(x, y) < threshold { columns[x] += 1 }
        }
        guard let firstInk = columns.firstIndex(where: { $0 > 0 }),
              let lastInk = columns.lastIndex(where: { $0 > 0 }) else { return nil }
        var gaps: [Gap] = []
        var x = firstInk
        while x <= lastInk {
            if columns[x] != 0 { x += 1; continue }
            let start = x
            while x <= lastInk && columns[x] == 0 { x += 1 }
            gaps.append(Gap(start: start, end: x))
        }
        guard count == 1 || !gaps.isEmpty else { return nil }
        var boundaries = [Int?](repeating: nil, count: count + 1)
        boundaries[0] = firstInk
        boundaries[count] = lastInk + 1
        if count > 1 {
            let font = NSFont(name: fontName, size: max(4, fontSize)) ?? NSFont.systemFont(ofSize: max(4, fontSize))
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [.font: font]))
            let ranges = ScannedCharacterMap.utf16Ranges(of: word)
            let totalAdvance = max(0.1, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            var expected: [Double] = []
            for index in 1..<count {
                let left = raw[index - 1], right = raw[index]
                let horizontalOverlap = min(left.maxX, right.maxX) - max(left.minX, right.minX)
                let independentBoxes = horizontalOverlap < min(left.width, right.width) * 0.4
                    && right.midX > left.midX
                if independentBoxes {
                    expected.append(Double((left.maxX + right.minX) * 0.5 * scaleX) - Double(x0))
                } else {
                    let advance = CTLineGetOffsetForStringIndex(line, ranges[index].location, nil)
                    expected.append(Double(firstInk) + Double(lastInk - firstInk + 1) * Double(advance / totalAdvance))
                }
            }
            // 单调匹配真实空白列。相连字（如 LT）的边界可以缺失，但不能因此让整词所有框
            // 都退回同一个词框；未分开的字组共框，后续严格删除仍拒绝只擦其中一部分。
            let n = count - 1
            let infinity = Double.greatestFiniteMagnitude
            let typicalWidth = max(1, Double(lastInk - firstInk + 1) / Double(count))
            var costs = Array(repeating: Array(repeating: infinity, count: gaps.count + 1), count: n + 1)
            var choices = Array(repeating: Array(repeating: UInt8(0), count: gaps.count + 1), count: n + 1)
            costs[0][0] = 0
            for boundary in 0...n {
                for gapIndex in 0...gaps.count where boundary > 0 || gapIndex > 0 {
                    if boundary > 0 {
                        costs[boundary][gapIndex] = costs[boundary - 1][gapIndex] + 0.12
                        choices[boundary][gapIndex] = 1
                    }
                    if gapIndex > 0, costs[boundary][gapIndex - 1] < costs[boundary][gapIndex] {
                        costs[boundary][gapIndex] = costs[boundary][gapIndex - 1]
                        choices[boundary][gapIndex] = 2
                    }
                    if boundary > 0, gapIndex > 0 {
                        let distance = abs(gaps[gapIndex - 1].center - expected[boundary - 1]) / typicalWidth
                        let match = costs[boundary - 1][gapIndex - 1] + distance * distance
                        if distance <= 0.34, match < costs[boundary][gapIndex] {
                            costs[boundary][gapIndex] = match
                            choices[boundary][gapIndex] = 3
                        }
                    }
                }
            }
            var boundary = n, gapIndex = gaps.count
            while boundary > 0 || gapIndex > 0 {
                switch choices[boundary][gapIndex] {
                case 1: boundary -= 1
                case 2: gapIndex -= 1
                case 3:
                    boundaries[boundary] = Int(gaps[gapIndex - 1].center.rounded(.down))
                    boundary -= 1
                    gapIndex -= 1
                default: return nil
                }
            }
        }
        var result = raw
        var character = 0
        while character < count {
            let first = character
            var end = first + 1
            while end < count && boundaries[end] == nil { end += 1 }
            let lower = first == 0 ? max(0, firstInk - 2) : boundaries[first]!
            let upper = end == count ? min(width, lastInk + 3) : boundaries[end]!
            guard upper > lower else { return nil }
            var minX = upper, maxX = -1, minY = height, maxY = -1
            var darkCount = 0
            var stack: [(Int, Int)] = []
            var visited = [Bool](repeating: false, count: (upper - lower) * height)
            for y in 0..<height {
                for x in lower..<upper where luminance(x, y) < threshold {
                    darkCount += 1
                    stack.append((x, y))
                    visited[y * (upper - lower) + x - lower] = true
                }
            }
            // 灰色抗锯齿外沿必须连到该字的实墨；不能把下一行探入框中的浅灰噪点
            // 也算进末句点，造成与相邻行保护框的假重叠。
            while let (x, y) = stack.popLast() {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(lower, x - 1)...min(upper - 1, x + 1) {
                        let index = ny * (upper - lower) + nx - lower
                        if !visited[index], luminance(nx, ny) < softThreshold {
                            visited[index] = true
                            stack.append((nx, ny))
                        }
                    }
                }
            }
            guard darkCount >= 3, maxX >= minX, maxY >= minY else { return nil }
            minX = max(lower, minX - 1); maxX = min(upper - 1, maxX + 1)
            minY = max(0, minY - 1); maxY = min(height - 1, maxY + 1)
            let rect = CGRect(x: CGFloat(x0 + minX) / scaleX,
                              y: pageSize.height - CGFloat(y0 + maxY + 1) / scaleY,
                              width: CGFloat(maxX - minX + 1) / scaleX, height: CGFloat(maxY - minY + 1) / scaleY)
            guard ScannedCharacterMap.validRect(rect) else { return nil }
            for index in first..<end { result[index] = rect }
            character = end
        }
        return result
    }
}
