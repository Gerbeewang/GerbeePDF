// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics

/// 长度单位换算（内部统一 pt：72 pt = 1 in，1 mm = 72/25.4 pt）。
public enum LengthUnit: String, CaseIterable, Sendable, Codable {
    case pt
    case mm
    case cm
    case inch

    public var displayName: String {
        switch self {
        case .pt: return "pt（点）"
        case .mm: return "mm（毫米）"
        case .cm: return "cm（厘米）"
        case .inch: return "in（英寸）"
        }
    }

    /// 每 1 单位包含多少 pt。
    public var pointsPerUnit: CGFloat {
        switch self {
        case .pt: return 1
        case .mm: return 72.0 / 25.4
        case .cm: return 72.0 / 2.54
        case .inch: return 72.0
        }
    }

    /// 数值（本单位）→ pt。
    public func toPoints(_ value: CGFloat) -> CGFloat { value * pointsPerUnit }

    /// pt → 数值（本单位）。
    public func fromPoints(_ points: CGFloat) -> CGFloat { points / pointsPerUnit }

    /// 把带单位的字符串（如 `10mm` / `2cm` / `1in` / `12pt` / `8`）解析为 pt。
    /// - 不带单位时按 `defaultUnit`（默认 pt）。
    public static func parsePoints(_ text: String, defaultUnit: LengthUnit = .pt) -> CGFloat? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "")
        guard !s.isEmpty else { return nil }
        let suffixes: [(String, LengthUnit)] = [("mm", .mm), ("cm", .cm), ("inch", .inch), ("in", .inch), ("pt", .pt)]
        for (suffix, unit) in suffixes where s.hasSuffix(suffix) {
            let num = String(s.dropLast(suffix.count))
            guard let v = Double(num) else { return nil }
            return unit.toPoints(CGFloat(v))
        }
        guard let v = Double(s) else { return nil }
        return defaultUnit.toPoints(CGFloat(v))
    }

    /// 把 pt 格式化为紧凑字符串（用于 UI 展示，如 `10mm` / `12pt`）。
    public func formatted(_ points: CGFloat, decimals: Int = 1) -> String {
        let v = fromPoints(points)
        if abs(v - v.rounded()) < 0.05 {
            return "\(Int(v.rounded()))\(rawValue)"
        }
        return String(format: "%.\(decimals)f%@", v, rawValue)
    }
}

/// 四边尺寸（上/下/左/右，统一存 pt）。
public struct EdgeInsetsPt: Sendable, Equatable, Codable {
    public var top: CGFloat
    public var bottom: CGFloat
    public var left: CGFloat
    public var right: CGFloat

    public init(top: CGFloat = 0, bottom: CGFloat = 0, left: CGFloat = 0, right: CGFloat = 0) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }

    public static let zero = EdgeInsetsPt()

    /// 解析 `10,10,10,10` 或 `10mm` / `10`（四边相同），单位后缀可选，缺省 `defaultUnit`。
    public static func parse(_ text: String, defaultUnit: LengthUnit = .pt) -> EdgeInsetsPt? {
        let parts = text.split(whereSeparator: { ",，".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }
        if parts.count == 1 {
            guard let v = LengthUnit.parsePoints(parts[0], defaultUnit: defaultUnit) else { return nil }
            return EdgeInsetsPt(top: v, bottom: v, left: v, right: v)
        }
        if parts.count == 2 {
            guard let v = LengthUnit.parsePoints(parts[0], defaultUnit: defaultUnit),
                  let h = LengthUnit.parsePoints(parts[1], defaultUnit: defaultUnit) else { return nil }
            return EdgeInsetsPt(top: v, bottom: v, left: h, right: h)
        }
        if parts.count == 4 {
            guard let t = LengthUnit.parsePoints(parts[0], defaultUnit: defaultUnit),
                  let r = LengthUnit.parsePoints(parts[1], defaultUnit: defaultUnit),
                  let b = LengthUnit.parsePoints(parts[2], defaultUnit: defaultUnit),
                  let l = LengthUnit.parsePoints(parts[3], defaultUnit: defaultUnit) else { return nil }
            return EdgeInsetsPt(top: t, bottom: b, left: l, right: r)
        }
        return nil
    }
}

/// 页面框（PDF /TrimBox 等）写入信息，单位 pt。
public struct PageBoxes: Sendable, Equatable, Codable {
    public var trimBox: CGRect?
    public var bleedBox: CGRect?
    public var artBox: CGRect?

    public init(trimBox: CGRect? = nil, bleedBox: CGRect? = nil, artBox: CGRect? = nil) {
        self.trimBox = trimBox
        self.bleedBox = bleedBox
        self.artBox = artBox
    }

    public static let none = PageBoxes()

    public var isEmpty: Bool { trimBox == nil && bleedBox == nil && artBox == nil }
}
