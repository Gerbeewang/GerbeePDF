// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import SwiftUI
import AppKit

/// #14 暗黑模式外观管理：三档（跟随系统 / 浅色 / 深色），存 UserDefaults。
public enum AppAppearance: String, CaseIterable {
    case system
    case light
    case dark

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    public static let defaultsKey = "GerbeePDFAppearance"

    /// CLI 解析：system|light|dark（大小写不敏感，支持 auto=system）。
    public static func parse(_ text: String) -> AppAppearance? {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "system", "auto", "follow": return .system
        case "light", "aqua", "浅色": return .light
        case "dark", "暗色", "深色": return .dark
        default: return nil
        }
    }

    public static func load() -> AppAppearance {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey), let a = AppAppearance(rawValue: raw) { return a }
        return .system
    }

    public func save() { UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey) }

    @MainActor
    public func apply() { NSApp.appearance = nsAppearance }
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
