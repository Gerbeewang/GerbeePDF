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

/// 统一连续映射：颜色层负责不透明度，材质仅作背景，不淡化文字或改变窗口布局。
struct LiquidGlassProfile: Equatable {
    let opacity: Double
    let backgroundOpacity: Double
    let materialOpacity: Double
    let tintOpacity: Double
    let borderOpacity: Double
    let borderWidth: CGFloat

    init(opacity: Double, increaseContrast: Bool = false, reduceTransparency: Bool = false) {
        let p = AppAppearance.clampLiquidGlassOpacity(opacity)
        let progress = p * p * (3 - 2 * p)
        let minimum = increaseContrast ? 0.38 : 0.18
        self.opacity = p
        backgroundOpacity = reduceTransparency ? 1 : minimum + (1 - minimum) * progress
        materialOpacity = reduceTransparency ? 0 : 1 - progress
        tintOpacity = 0.18 + 0.32 * progress
        borderOpacity = increaseContrast ? 0.35 : 0.14
        borderWidth = increaseContrast ? 1.4 : 1
    }
}

enum LiquidGlassPalette {
    static func customTintColor(tintHex: String?) -> NSColor? {
        guard let hex = AppAppearance.normalizeLiquidGlassTintHex(tintHex),
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        // Hex 偏好与颜色选择器统一使用 sRGB，避免 calibrated RGB 转换造成色值漂移。
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                       green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static func backgroundColor(tintHex: String?, appearance: NSAppearance, increaseContrast: Bool = false) -> NSColor {
        var neutral = NSColor.windowBackgroundColor
        var foreground = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            neutral = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .gray
            foreground = NSColor.labelColor.usingColorSpace(.sRGB) ?? .black
        }
        guard let tint = customTintColor(tintHex: tintHex) else { return neutral }
        func mixed(_ amount: CGFloat) -> NSColor {
            NSColor(srgbRed: neutral.redComponent * (1 - amount) + tint.redComponent * amount,
                    green: neutral.greenComponent * (1 - amount) + tint.greenComponent * amount,
                    blue: neutral.blueComponent * (1 - amount) + tint.blueComponent * amount, alpha: 1)
        }
        func luminance(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> Double {
            func linear(_ channel: CGFloat) -> Double {
                let c = Double(channel)
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        func contrast(_ background: NSColor) -> Double {
            let a = foreground.alphaComponent
            let front = luminance(foreground.redComponent * a + background.redComponent * (1 - a),
                                  foreground.greenComponent * a + background.greenComponent * (1 - a),
                                  foreground.blueComponent * a + background.blueComponent * (1 - a))
            let back = luminance(background.redComponent, background.greenComponent, background.blueComponent)
            return (max(front, back) + 0.05) / (min(front, back) + 0.05)
        }
        // 极亮/极暗自定义色适量着色；若影响主文字对比度，降低着色比例而不是改变文字语义色。
        let target = min(increaseContrast ? 7.0 : 4.5, contrast(neutral))
        var low: CGFloat = 0
        var high: CGFloat = increaseContrast ? 0.18 : 0.35
        if contrast(mixed(high)) >= target { return mixed(high) }
        for _ in 0..<20 {
            let middle = (low + high) / 2
            if contrast(mixed(middle)) >= target { low = middle } else { high = middle }
        }
        return mixed(low)
    }

    static func dynamicColor(tintHex: String?, increaseContrast: Bool = false) -> NSColor {
        NSColor(name: nil) { appearance in
            backgroundColor(tintHex: tintHex, appearance: appearance, increaseContrast: increaseContrast)
        }
    }
}

/// 窗口级液体玻璃协调器：根据当前外观模式自动切换窗口的通透标题栏、`.fullSizeContentView` 与分隔线样式。
/// 切换至「液体玻璃」时 `.fullSizeContentView` 仅延伸 `.behindWindow` 窗口背景至顶栏下方（透出桌面/后方窗口），
/// 前景、侧栏与 PDF/富媒体视口严格遵守原生顶部安全区（`contentLayoutRect`），正文绝不进入顶部。
/// 切回「跟随系统 / 浅色 / 深色」或开启减少透明度时自动还原。
@MainActor
final class LiquidGlassWindowCoordinator {
    static let shared = LiquidGlassWindowCoordinator()
    private var windows: [ObjectIdentifier: WeakWindowBox] = [:]
    private var customizingWindows: Set<ObjectIdentifier> = []
    private let accessibilityOptions: @MainActor () -> (reduceTransparency: Bool, increaseContrast: Bool)
    private var appearanceObserver: NSObjectProtocol?

    private final class WeakWindowBox {
        weak var window: NSWindow?
        init(_ w: NSWindow) { self.window = w }
    }

    init(accessibilityOptions: @escaping @MainActor () -> (reduceTransparency: Bool, increaseContrast: Bool) = {
        let state = LiquidGlassEnvironmentState.shared
        return (state.reduceTransparency, state.increaseContrast)
    }) {
        self.accessibilityOptions = accessibilityOptions
        appearanceObserver = NotificationCenter.default.addObserver(
            forName: .gerbeeAppearanceChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyToAllWindows() }
        }
    }

    deinit {
        if let appearanceObserver { NotificationCenter.default.removeObserver(appearanceObserver) }
    }

    func register(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        windows[key] = WeakWindowBox(window)
        apply(to: window)
    }

    /// 打开原生工具栏定制面板期间临时暂停 `.fullSizeContentView`，保证顶部 NSToolbar 整个区域 100% 易于拖放吸附；
    /// 面板关闭后恢复背景延伸，让顶部低强度玻璃继续透出软件背后的桌面/窗口（正文仍位于顶栏与标签行以下）。
    func setToolbarCustomizationActive(_ active: Bool, for window: NSWindow) {
        let key = ObjectIdentifier(window)
        if active {
            customizingWindows.insert(key)
        } else {
            customizingWindows.remove(key)
        }
        apply(to: window)
        if active { window.contentView?.superview?.layoutSubtreeIfNeeded() }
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
        let key = ObjectIdentifier(window)
        let env = AppEnvironment.shared
        let options = accessibilityOptions()
        let glassActive = env.appearance == .liquidGlass
            && AppAppearance.isLiquidGlassSupported(reduceTransparency: options.reduceTransparency)
        let contrast = options.increaseContrast
        let profile = LiquidGlassProfile(opacity: env.liquidGlassOpacity, increaseContrast: contrast)
        let isCustomizing = customizingWindows.contains(key)
        window.titleVisibility = .hidden

        if glassActive {
            // 透明度只更新颜色，不再反复重建标题栏；原生定制期间单独暂停内容延伸。
            if !isCustomizing {
                if !window.styleMask.contains(.fullSizeContentView) {
                    window.styleMask.insert(.fullSizeContentView)
                }
            } else if window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.remove(.fullSizeContentView)
            }
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isOpaque = profile.opacity == 1
            window.backgroundColor = LiquidGlassPalette.dynamicColor(tintHex: env.liquidGlassTintHex, increaseContrast: contrast)
                .withAlphaComponent(CGFloat(profile.backgroundOpacity))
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

/// 窗口只在 NSWindow.backgroundColor 着色；底衬保持同一视图，连续衰减，不重复叠加同色 alpha。
struct LiquidGlassWindowBackdrop: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared

    var body: some View {
        if glassState.isActive(for: env.appearance) {
            let profile = LiquidGlassProfile(opacity: env.liquidGlassOpacity, increaseContrast: glassState.increaseContrast)
            BehindWindowVibrancyView()
                .opacity(profile.materialOpacity)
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

/// 液体玻璃镜面高光反射边框：还原 macOS 26 Apple Liquid Glass 左上角高光与右下角柔光折射边缘。
private struct LiquidGlassSpecularRim<S: InsettableShape>: View {
    let shape: S
    let opacity: Double
    let increaseContrast: Bool

    var body: some View {
        let topHighlight = increaseContrast ? 0.80 : (0.52 + (1.0 - opacity) * 0.28)
        let bottomReflect = increaseContrast ? 0.45 : (0.20 + (1.0 - opacity) * 0.16)
        shape
            .strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(topHighlight), location: 0.0),
                        .init(color: Color.white.opacity(0.08), location: 0.42),
                        .init(color: Color.white.opacity(0.04), location: 0.68),
                        .init(color: Color.white.opacity(bottomReflect), location: 1.0),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: increaseContrast ? 1.4 : 1.0
            )
            .allowsHitTesting(false)
    }
}

/// 液体玻璃顶部柔光折射层：在通透模式下模拟玻璃表层的微妙光泽反射。
private struct LiquidGlassGlossOverlay<S: Shape>: View {
    let shape: S
    let opacity: Double

    var body: some View {
        LinearGradient(
            colors: [
                Color.white.opacity(max(0.04, (1.0 - opacity) * 0.16)),
                Color.clear,
                Color.white.opacity(max(0.02, (1.0 - opacity) * 0.06)),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}

/// 原生材质始终为 regular，由内容下方的着色底层连续覆盖，不在中间档切换材质类型。
#if compiler(>=6.2)
@available(macOS 26.0, *)
func gerbeeAdaptiveNativeGlass(profile: LiquidGlassProfile, color: Color, interactive: Bool) -> Glass {
    Glass.regular.tint(color.opacity(profile.tintOpacity)).interactive(interactive)
}
#endif

/// 真实内容必须由玻璃承载，避免融合容器把独立背景提升到文字上方。透明度只属于内容下方的底色。
private struct LiquidGlassContentModifier<S: InsettableShape>: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var glassState = LiquidGlassEnvironmentState.shared
    let shape: S
    var interactive = false

    func body(content: Content) -> some View {
        let active = glassState.isActive(for: env.appearance)
        let profile = LiquidGlassProfile(opacity: env.liquidGlassOpacity,
                                         increaseContrast: glassState.increaseContrast,
                                         reduceTransparency: !active)
        let color = Color(nsColor: active
            ? LiquidGlassPalette.dynamicColor(tintHex: env.liquidGlassTintHex, increaseContrast: glassState.increaseContrast)
            : .windowBackgroundColor)
        let usesNativeGlass: Bool = {
            #if compiler(>=6.2)
            if active, #available(macOS 26.0, *) { return true }
            #endif
            return false
        }()
        // 原生 macOS 26+ Liquid Glass 自带光学边缘高光与折射，普通对比度下不再叠加平面描边压暗亮边；
        // 仅在「提高对比度」或旧系统/回退模式下保留辅助描边。
        let showFallbackBorder = !usesNativeGlass || glassState.increaseContrast
        return Group {
            if active {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    content
                        .background(shape.fill(color.opacity(profile.backgroundOpacity)).allowsHitTesting(false))
                        .glassEffect(gerbeeAdaptiveNativeGlass(profile: profile, color: color, interactive: interactive), in: shape)
                } else {
                    content.background {
                        fallbackBackground(profile: profile, color: color)
                    }
                }
                #else
                content.background {
                    fallbackBackground(profile: profile, color: color)
                }
                #endif
            } else {
                content.background(shape.fill(color).allowsHitTesting(false))
            }
        }
        .overlay {
            if showFallbackBorder {
                shape.strokeBorder(Color.primary.opacity(profile.borderOpacity), lineWidth: profile.borderWidth)
                    .allowsHitTesting(false)
            }
        }
    }

    private func fallbackBackground(profile: LiquidGlassProfile, color: Color) -> some View {
        ZStack {
            shape.fill(.regularMaterial).opacity(profile.materialOpacity)
            shape.fill(color.opacity(profile.backgroundOpacity))
        }
        .allowsHitTesting(false)
    }
}

private struct LiquidGlassSurfaceModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    var cornerRadius: CGFloat
    var paddingH: CGFloat
    var paddingV: CGFloat
    var interactive: Bool

    func body(content: Content) -> some View {
        if env.appearance == .liquidGlass {
            content
                .padding(.horizontal, paddingH)
                .padding(.vertical, paddingV)
                .modifier(LiquidGlassContentModifier(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), interactive: interactive))
        } else {
            content
        }
    }
}

private struct LiquidGlassCapsuleModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment
    var interactive: Bool

    func body(content: Content) -> some View {
        if env.appearance == .liquidGlass {
            content.modifier(LiquidGlassContentModifier(shape: Capsule(), interactive: interactive))
        } else {
            content
        }
    }
}

private struct LiquidGlassBarBackgroundModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment

    func body(content: Content) -> some View {
        if env.appearance == .liquidGlass {
            content
                .modifier(LiquidGlassContentModifier(shape: RoundedRectangle(cornerRadius: 15, style: .continuous)))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
        } else {
            content
        }
    }
}

/// 侧栏与其他表面共享底色曲线，保留悬浮圆角及原有内边距。
private struct LiquidGlassSidebarContainerModifier: ViewModifier {
    @EnvironmentObject private var env: AppEnvironment

    func body(content: Content) -> some View {
        if env.appearance == .liquidGlass {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            content
                .scrollContentBackground(.hidden)
                .clipShape(shape)
                .modifier(LiquidGlassContentModifier(shape: shape))
                .padding(.leading, 10)
                .padding(.vertical, 8)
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
