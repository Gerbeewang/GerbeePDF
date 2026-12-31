// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import SwiftUI
import AppKit

/// #14 暗黑模式外观管理：跟随系统 / 浅色 / 深色 / 液体玻璃（Issue #35，macOS 专属），存 UserDefaults。
public enum AppAppearance: String, CaseIterable {
    case system
    case light
    case dark
    case liquidGlass

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        case .liquidGlass: return "液体玻璃"
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system, .liquidGlass: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system, .liquidGlass: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    public static let defaultsKey = "GerbeePDFAppearance"
    public static let liquidGlassOpacityDefaultsKey = "GerbeePDFLiquidGlassOpacity"
    /// 液体玻璃默认不透明度（0.0 纯透镜面折射 ~ 1.0 完全不透明，默认 0.25 呈现原生 Apple 清透液态玻璃折射感）。
    public static let defaultLiquidGlassOpacity: Double = 0.25

    public static func clampLiquidGlassOpacity(_ value: Double) -> Double {
        max(0.0, min(1.0, value))
    }

    public static func loadLiquidGlassOpacity() -> Double {
        if UserDefaults.standard.object(forKey: liquidGlassOpacityDefaultsKey) != nil {
            return clampLiquidGlassOpacity(UserDefaults.standard.double(forKey: liquidGlassOpacityDefaultsKey))
        }
        return defaultLiquidGlassOpacity
    }

    public static func saveLiquidGlassOpacity(_ value: Double) {
        UserDefaults.standard.set(clampLiquidGlassOpacity(value), forKey: liquidGlassOpacityDefaultsKey)
    }

    /// 系统是否满足原生 Liquid Glass 条件：macOS 26+ 且未开启「减少透明度」辅助功能。
    /// 低版本系统或「减少透明度」开启时安全回退为标准系统外观（自动跟随系统深浅色），不影响应用运行与文档内容。
    public static func isLiquidGlassSupported(
        reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
        majorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> Bool {
        majorVersion >= 26 && !reduceTransparency
    }

    /// 当前外观下玻璃表面是否应启用原生/毛玻璃效果。
    public var usesLiquidGlassSurfaces: Bool {
        self == .liquidGlass && Self.isLiquidGlassSupported()
    }

    /// CLI 解析：system|light|dark|glass（大小写不敏感，支持 auto=system、liquidglass/liquid-glass=liquidGlass）。
    public static func parse(_ text: String) -> AppAppearance? {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "system", "auto", "follow": return .system
        case "light", "aqua", "浅色": return .light
        case "dark", "暗色", "深色": return .dark
        case "glass", "liquidglass", "liquid-glass", "liquid_glass", "液体玻璃": return .liquidGlass
        default: return nil
        }
    }

    public static func load() -> AppAppearance {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey), let a = AppAppearance(rawValue: raw) { return a }
        return .system
    }

    public func save() { UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey) }

    @MainActor
    public func apply() {
        // liquidGlass 的 nsAppearance 为 nil，自动跟随系统深浅色；PDF 文档内容色/打印/导出/缩略图完全不受影响
        NSApp.appearance = nsAppearance
        NotificationCenter.default.post(name: .gerbeeAppearanceChanged, object: self)
    }
}

public extension Notification.Name {
    static let gerbeeAppearanceChanged = Notification.Name("com.gerbee.gerbeepdf.appearanceChanged")
}

/// PDF 页面显示模式（仅显示层，非破坏性，不影响文档内容、缩略图、导出、打印）。
public enum GerbeePDFDisplayMode: String, CaseIterable, Codable {
    case original
    case inverted
    case grayscale
    case paperGray

    public var displayName: String {
        switch self {
        case .original: return "原样（白底）"
        case .inverted: return "反色（夜间阅读）"
        case .grayscale: return "灰度"
        case .paperGray: return "纸张灰"
        }
    }

    public static let defaultsKey = "GerbeePDFDisplayMode"

    /// CLI 解析：original|inverted|grayscale|papergray（支持别名 invert/gray/grey/paper）。
    public static func parse(_ text: String) -> GerbeePDFDisplayMode? {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "original", "none", "normal", "原样": return .original
        case "inverted", "invert", "dark", "night", "反色": return .inverted
        case "grayscale", "greyscale", "gray", "grey", "灰度": return .grayscale
        case "papergray", "paper-grey", "paper-gray", "paper", "纸张灰": return .paperGray
        default: return nil
        }
    }

    public static func load() -> GerbeePDFDisplayMode {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey), let m = GerbeePDFDisplayMode(rawValue: raw) { return m }
        return .original
    }

    public func save() { UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey) }
}
