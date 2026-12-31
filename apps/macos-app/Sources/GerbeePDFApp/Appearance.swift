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

// MARK: - #35 液体玻璃（Liquid Glass）外观表面与窗口协调器

/// 轻量全局观察器：在液体玻璃模式下监听系统「减少透明度」和「提高对比度」辅助功能开关，
/// 确保玻璃材质即时生效或安全回退。
@MainActor
final class LiquidGlassEnvironmentState: ObservableObject {
    static let shared = LiquidGlassEnvironmentState()
    @Published private(set) var reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    @Published private(set) var increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

    private init() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                let st = LiquidGlassEnvironmentState.shared
                st.reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                st.increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                LiquidGlassWindowCoordinator.shared.applyToAllWindows()
            }
        }
    }

    func isActive(for appearance: AppAppearance) -> Bool {
        appearance == .liquidGlass && AppAppearance.isLiquidGlassSupported(reduceTransparency: reduceTransparency)
    }
}

/// 窗口级液体玻璃协调器：根据当前外观模式自动切换窗口的通透标题栏、`.fullSizeContentView` 与分隔线样式。
/// 切换至「液体玻璃」时激活全窗口通透玻璃底层；切回「跟随系统 / 浅色 / 深色」或开启减少透明度时自动还原。
@MainActor
final class LiquidGlassWindowCoordinator {
    static let shared = LiquidGlassWindowCoordinator()
    private var windows: [ObjectIdentifier: WeakWindowBox] = [:]

    private final class WeakWindowBox {
        weak var window: NSWindow?
        init(_ w: NSWindow) { self.window = w }
    }

    private init() {
        NotificationCenter.default.addObserver(
            forName: .gerbeeAppearanceChanged,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                LiquidGlassWindowCoordinator.shared.applyToAllWindows()
            }
        }
    }

    func register(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        windows[key] = WeakWindowBox(window)
        apply(to: window)
    }

    func applyToAllWindows() {
        windows = windows.filter { $0.value.window != nil }
        for box in windows.values {
            if let w = box.window {
                apply(to: w)
            }
        }
    }

    func apply(to window: NSWindow) {
        let glassActive = LiquidGlassEnvironmentState.shared.isActive(for: AppEnvironment.shared.appearance)
        if glassActive {
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isOpaque = false
            window.backgroundColor = .clear
        } else {
            if window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.remove(.fullSizeContentView)
            }
            window.titlebarAppearsTransparent = false
            window.titlebarSeparatorStyle = .automatic
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
        }
    }
}

/// 窗口背后透射材质底衬（仅在液体玻璃激活时启用）：让桌面壁纸的柔和色光透过窗口边缘、工具栏与悬浮侧栏自然映射，
/// 为前方的 Apple 原生 `.glassEffect()` 卡片与胶囊提供真实的光线折射层次。
struct LiquidGlassWindowBackdrop: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    var body: some View {
        if glassState.isActive(for: env.appearance) {
            BehindWindowVibrancyView()
                .ignoresSafeArea()
                .allowsHitTesting(false)
        } else {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

private struct BehindWindowVibrancyView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .underWindowBackground
        nsView.blendingMode = .behindWindow
        nsView.state = .followsWindowActiveState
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
        #if compiler(>=6.2)
        if !reduceTransparencyFallback, #available(macOS 26.0, *) {
            let v = NSGlassEffectView()
            v.cornerRadius = cornerRadius
            v.style = .regular
            return v
        }
        #endif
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
    var interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let active = glassState.isActive(for: env.appearance)
        if active {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content
                    .padding(.horizontal, paddingH)
                    .padding(.vertical, paddingV)
                    .glassEffect(
                        interactive ? .regular.interactive() : .regular,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(
                                Color.primary.opacity(glassState.increaseContrast ? 0.35 : 0.08),
                                lineWidth: glassState.increaseContrast ? 1.2 : 0.5
                            )
                            .allowsHitTesting(false)
                    )
            } else {
                content
                    .padding(.horizontal, paddingH)
                    .padding(.vertical, paddingV)
                    .background(NativeGlassBackground(cornerRadius: cornerRadius))
            }
            #else
            content
                .padding(.horizontal, paddingH)
                .padding(.vertical, paddingV)
                .background(NativeGlassBackground(cornerRadius: cornerRadius))
            #endif
        } else if env.appearance == .liquidGlass {
            // 系统不支持或开启「减少透明度」时的安全高对比回退
            content
                .padding(.horizontal, paddingH)
                .padding(.vertical, paddingV)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.primary.opacity(glassState.increaseContrast ? 0.35 : 0.14), lineWidth: 1)
                        .allowsHitTesting(false)
                )
        } else {
            // 跟随系统 / 浅色 / 深色：完全保持原有视图与背景不变
            content
        }
    }
}

private struct LiquidGlassCapsuleModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared
    var interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if glassState.isActive(for: env.appearance) {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule())
            } else {
                content.background(.regularMaterial, in: Capsule())
            }
            #else
            content.background(.regularMaterial, in: Capsule())
            #endif
        } else {
            content
        }
    }
}

private struct LiquidGlassBarBackgroundModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    @ViewBuilder
    func body(content: Content) -> some View {
        if glassState.isActive(for: env.appearance) {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(
                                Color.primary.opacity(glassState.increaseContrast ? 0.32 : 0.08),
                                lineWidth: glassState.increaseContrast ? 1.0 : 0.5
                            )
                            .allowsHitTesting(false)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            } else {
                content.background(NativeGlassBackground(cornerRadius: 12))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
            #else
            content.background(NativeGlassBackground(cornerRadius: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            #endif
        } else {
            // 非液体玻璃模式保持系统标准窗口背景
            content
        }
    }
}

/// 液体玻璃模式下侧栏容器：转为 macOS 26 标志性的悬浮圆角液体玻璃侧栏卡片（列表底色透明以透出原生玻璃折射）。
private struct LiquidGlassSidebarContainerModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    @ViewBuilder
    func body(content: Content) -> some View {
        if glassState.isActive(for: env.appearance) {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content
                    .scrollContentBackground(.hidden)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(
                                Color.primary.opacity(glassState.increaseContrast ? 0.35 : 0.09),
                                lineWidth: glassState.increaseContrast ? 1.2 : 0.6
                            )
                            .allowsHitTesting(false)
                    )
                    .padding(.leading, 10)
                    .padding(.vertical, 8)
            } else {
                content
                    .scrollContentBackground(.hidden)
                    .background(NativeGlassBackground(cornerRadius: 16))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.leading, 10)
                    .padding(.vertical, 8)
            }
            #else
            content
                .scrollContentBackground(.hidden)
                .background(NativeGlassBackground(cornerRadius: 16))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.leading, 10)
                .padding(.vertical, 8)
            #endif
        } else {
            content
        }
    }
}

private struct LiquidGlassActionButtonModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared
    let prominent: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if glassState.isActive(for: env.appearance) {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                if prominent {
                    content.buttonStyle(.glassProminent)
                } else {
                    content.buttonStyle(.glass)
                }
            } else {
                if prominent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
            }
            #else
            if prominent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
            #endif
        } else {
            if prominent {
                content.buttonStyle(.borderedProminent)
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }
}

/// 跨 SDK 安全的 `GlassEffectContainer` 包装：在液体玻璃激活且 SDK >= macOS 26 时启用苹果原生玻璃容器融合渲染。
struct GerbeeGlassContainer<Content: View>: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        if glassState.isActive(for: env.appearance) {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: spacing) {
                    content()
                }
            } else {
                content()
            }
            #else
            content()
            #endif
        } else {
            content()
        }
    }
}

extension View {
    /// #35 液体玻璃浮动/分组表面：仅在液体玻璃模式且系统支持时启用原生玻璃，否则回退标准外观。
    func gerbeeLiquidGlassSurface(cornerRadius: CGFloat = 12, paddingH: CGFloat = 10, paddingV: CGFloat = 6, interactive: Bool = false) -> some View {
        modifier(LiquidGlassSurfaceModifier(cornerRadius: cornerRadius, paddingH: paddingH, paddingV: paddingV, interactive: interactive))
    }

    /// #35 液体玻璃胶囊控件（支持液态交互高光）。
    func gerbeeLiquidGlassCapsule(interactive: Bool = true) -> some View {
        modifier(LiquidGlassCapsuleModifier(interactive: interactive))
    }

    /// #35 整条栏（标签栏 / 文档头栏）悬浮圆角玻璃背景：非液体玻璃模式下保持原样。
    func gerbeeLiquidGlassBarBackground() -> some View {
        modifier(LiquidGlassBarBackgroundModifier())
    }

    /// #35 侧栏容器悬浮圆角玻璃面板（隐藏默认列表实色背景，透出原生玻璃材质）。
    func gerbeeLiquidGlassSidebarContainer() -> some View {
        modifier(LiquidGlassSidebarContainerModifier())
    }

    /// #35 按钮在液体玻璃模式下使用原生 `.glass` / `.glassProminent` 样式，其余外观保持 `.bordered` / `.borderedProminent`。
    func gerbeeAdaptiveGlassButton(prominent: Bool = false) -> some View {
        modifier(LiquidGlassActionButtonModifier(prominent: prominent))
    }
}

/// #37 按窗口生命周期把定制控制器挂到 `window.toolbar` 上。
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
