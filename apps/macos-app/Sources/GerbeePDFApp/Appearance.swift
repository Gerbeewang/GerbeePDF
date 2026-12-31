// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import CoreImage
import PDFCoreKit

/// PDF 显示层非破坏性滤镜：只影响屏幕显示，不影响文档内容、打印、导出、缩略图。
/// 只选定单一宿主层（NSScrollView.documentView 优先，其次 scrollView，最后 PDFView 自身）挂载 filters，
/// 并显式清空其余图层/子视图的 filters，避免父子两层同时叠加导致反色相互抵消或纸灰亮度重复叠加。
extension GerbeePDFView {
    private func displayFilters(for mode: GerbeePDFDisplayMode) -> [CIFilter] {
        switch mode {
        case .original:
            return []
        case .inverted:
            return [CIFilter(name: "CIColorInvert")].compactMap { $0 }
        case .grayscale:
            return [CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0])].compactMap { $0 }
        case .paperGray:
            return [CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0.2, kCIInputBrightnessKey: 0.15])].compactMap { $0 }
        }
    }

    private var hostView: NSView {
        if let scroll = subviews.compactMap({ $0 as? NSScrollView }).first {
            return scroll.documentView ?? scroll
        }
        return self
    }

    /// 递归清空一个视图及其所有子视图/子层的 filters（不触碰目标宿主层本身）。
    private func clearFilters(in view: NSView, skipping host: NSView) {
        if view !== host {
            view.layer?.filters = nil
            if let subs = view.layer?.sublayers {
                for l in subs { l.filters = nil }
            }
        }
        for sub in view.subviews { clearFilters(in: sub, skipping: host) }
    }

    func applyDisplayMode(_ mode: GerbeePDFDisplayMode) {
        let ciFilters = displayFilters(for: mode)
        let filters: [Any] = mode == .original ? [] : ciFilters
        let host = hostView
        // 先清空整棵树（PDFView 自身、scrollView、所有子孙视图/图层）上的滤镜
        clearFilters(in: self, skipping: host)
        layer?.filters = nil
        if let scroll = subviews.compactMap({ $0 as? NSScrollView }).first, scroll !== host {
            scroll.layer?.filters = nil
            if let subs = scroll.layer?.sublayers { for l in subs { l.filters = nil } }
        }
        // 只给单一宿主层挂滤镜（目标层本身及其直接子层清空，避免重复）
        host.wantsLayer = true
        host.layerUsesCoreImageFilters = true
        if mode == .original {
            host.layer?.filters = nil
            if let subs = host.layer?.sublayers { for l in subs { l.filters = nil } }
        } else {
            host.layer?.filters = filters
            if let subs = host.layer?.sublayers { for l in subs { l.filters = nil } }
        }
        host.needsDisplay = true
        needsDisplay = true
    }
}

// MARK: - #35 液体玻璃（Liquid Glass）外观表面组件

/// 轻量全局观察器：在液体玻璃模式下监听系统「减少透明度」开关变化，让玻璃表面即时切换/回退。
@MainActor
final class LiquidGlassEnvironmentState: ObservableObject {
    static let shared = LiquidGlassEnvironmentState()
    @Published private(set) var reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

    private init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSNotification.Name("NSWorkspaceAccessibilityDisplayShouldReduceTransparencyDidChangeNotification"),
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                LiquidGlassEnvironmentState.shared.reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            }
        }
    }

    func isActive(for appearance: AppAppearance) -> Bool {
        appearance == .liquidGlass && AppAppearance.isLiquidGlassSupported(reduceTransparency: reduceTransparency)
    }
}

/// AppKit `NSGlassEffectView` 原生玻璃背景包装（macOS 26+；低版本或开启减少透明度时回退系统毛玻璃材质）。
struct NativeGlassBackground: NSViewRepresentable {
    var cornerRadius: CGFloat = 12
    var reduceTransparencyFallback: Bool = false

    func makeNSView(context: Context) -> NSView {
        makeView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.needsDisplay = true
    }

    func makeView() -> NSView {
        if !reduceTransparencyFallback, #available(macOS 26.0, *) {
            let v = NSGlassEffectView()
            v.cornerRadius = cornerRadius
            v.style = .regular
            return v
        }
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .withinWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.masksToBounds = true
        return v
    }
}

private struct LiquidGlassSurfaceModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    var cornerRadius: CGFloat
    var paddingH: CGFloat
    var paddingV: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        let active = glassState.isActive(for: env.appearance)
        if active {
            content
                .padding(.horizontal, paddingH)
                .padding(.vertical, paddingV)
                .background {
                    if #available(macOS 26.0, *) {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.clear)
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    } else {
                        NativeGlassBackground(cornerRadius: cornerRadius)
                    }
                }
        } else if env.appearance == .liquidGlass {
            // 系统不支持或开启「减少透明度」时的安全回退：使用半透明语义色与低透明度细边框，保证可读性
            content
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.96))
                )
        } else {
            // 跟随系统 / 浅色 / 深色：完全保持原有视图与背景不变
            content
        }
    }
}

extension View {
    /// #35 液体玻璃浮动/分组表面：仅在液体玻璃模式且系统支持时启用原生玻璃，否则回退标准外观。
    func gerbeeLiquidGlassSurface(cornerRadius: CGFloat = 12, paddingH: CGFloat = 10, paddingV: CGFloat = 6) -> some View {
        modifier(LiquidGlassSurfaceModifier(cornerRadius: cornerRadius, paddingH: paddingH, paddingV: paddingV))
    }
}

private struct LiquidGlassBarBackgroundModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    func body(content: Content) -> some View {
        if glassState.isActive(for: env.appearance) {
            if #available(macOS 26.0, *) {
                content.background(
                    Rectangle()
                        .fill(Color.clear)
                        .glassEffect(.regular.interactive(false), in: Rectangle())
                        .allowsHitTesting(false)
                )
            } else {
                content.background(NativeGlassBackground(cornerRadius: 0))
            }
        } else {
            // 非液体玻璃模式保持系统标准窗口背景
            content
        }
    }
}

/// 液体玻璃模式下侧栏容器背景透明化：让原生玻璃材质直接透出而非被默认侧栏实色遮挡。
private struct LiquidGlassSidebarContainerModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    func body(content: Content) -> some View {
        if glassState.isActive(for: env.appearance) {
            content
                .scrollContentBackground(.hidden)
                .background {
                    if #available(macOS 26.0, *) {
                        Rectangle()
                            .fill(Color.clear)
                            .glassEffect(.clear, in: Rectangle())
                            .allowsHitTesting(false)
                    } else {
                        NativeGlassBackground(cornerRadius: 0)
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    /// #35 整条栏（标签栏 / 文档头栏）玻璃背景：非液体玻璃模式下保持原样。
    func gerbeeLiquidGlassBarBackground() -> some View {
        modifier(LiquidGlassBarBackgroundModifier())
    }

    /// #35 侧栏容器玻璃背景（隐藏默认列表实色背景，透出原生玻璃材质）。
    func gerbeeLiquidGlassSidebarContainer() -> some View {
        modifier(LiquidGlassSidebarContainerModifier())
    }
}

/// #37 按窗口生命周期把定制控制器挂到 SwiftUI 原生 `window.toolbar` 上（绝不替换 toolbar 指针身份，
/// 防止 SwiftUI BarAppearanceBridge 在销毁旧 bridge 时对 displayMode 执行 removeObserver 崩溃）。
@MainActor
enum GerbeeToolbarAttachmentRegistry {
    private static var controllers: [ObjectIdentifier: GerbeeToolbarAttachment] = [:]
    private static var windowKeys: [ObjectIdentifier: NSWindow] = [:]

    static func attach(to window: NSWindow) {
        let key = ObjectIdentifier(window)
        windowKeys[key] = window
        if window.styleMask.contains(.titled) {
            window.toolbarStyle = .unified
        }
        if let existing = controllers[key] {
            if let winTb = window.toolbar, existing.toolbar !== winTb {
                existing.detach()
                let ctrl = GerbeeToolbarAttachment(window: window, toolbar: winTb)
                controllers[key] = ctrl
            } else if window.toolbar == nil {
                scheduleRetry(window: window, attempts: 20)
            }
            return
        }
        if let tb = window.toolbar {
            controllers[key] = GerbeeToolbarAttachment(window: window, toolbar: tb)
            registerCloseObserver(key: key, window: window)
        } else {
            scheduleRetry(window: window, attempts: 20)
        }
    }

    static func reattachIfNeeded(to window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard let tb = window.toolbar else { return }
        if let existing = controllers[key], existing.toolbar === tb {
            existing.items = ToolbarLayoutStore.shared.load()
            return
        }
        controllers[key]?.detach()
        controllers[key] = GerbeeToolbarAttachment(window: window, toolbar: tb)
    }

    private static func scheduleRetry(window: NSWindow, attempts: Int) {
        guard attempts > 0 else { return }
        let key = ObjectIdentifier(window)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            Task { @MainActor in
                guard windowKeys[key] != nil else { return }
                if let tb = window.toolbar {
                    if let existing = controllers[key] {
                        existing.detach()
                    }
                    controllers[key] = GerbeeToolbarAttachment(window: window, toolbar: tb)
                    registerCloseObserver(key: key, window: window)
                } else {
                    scheduleRetry(window: window, attempts: attempts - 1)
                }
            }
        }
    }

    private static func registerCloseObserver(key: ObjectIdentifier, window: NSWindow) {
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { _ in
            Task { @MainActor in
                controllers[key]?.detach()
                controllers[key] = nil
                windowKeys[key] = nil
            }
        }
    }

    /// 查找指定窗口当前挂接的工具栏控制器。
    static func controller(for window: NSWindow) -> GerbeeToolbarAttachment? {
        controllers[ObjectIdentifier(window)]
    }
}
