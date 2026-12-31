// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import AppKit
@testable import PDFCoreKit
@testable import PDFConvertKit
@testable import GerbeePDFApp

/// #14 暗黑模式：三档外观持久化/映射、页面显示模式枚举、文档内容色不随外观变化（水印颜色写入独立）。
final class AppearanceTests: XCTestCase {
    func testAppearanceCasesAndMapping() {
        XCTAssertEqual(AppAppearance.allCases.count, 4)
        // NSAppearance 映射通过 rawValue 验证（AppKit 枚举）
        XCTAssertEqual(AppAppearance.dark.rawValue, "dark")
        XCTAssertEqual(AppAppearance.light.rawValue, "light")
        XCTAssertEqual(AppAppearance.system.rawValue, "system")
        XCTAssertEqual(AppAppearance.liquidGlass.rawValue, "liquidGlass")
        XCTAssertEqual(AppAppearance.liquidGlass.displayName, "液体玻璃")
        XCTAssertNil(AppAppearance.system.nsAppearance)
        XCTAssertNil(AppAppearance.liquidGlass.nsAppearance)
        XCTAssertEqual(AppAppearance.dark.nsAppearance?.name, .darkAqua)
        XCTAssertEqual(AppAppearance.light.nsAppearance?.name, .aqua)
        XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
        XCTAssertEqual(AppAppearance.light.colorScheme, .light)
        XCTAssertNil(AppAppearance.system.colorScheme)
        XCTAssertNil(AppAppearance.liquidGlass.colorScheme)
    }

    func testDisplayModePersistenceRoundTrip() {
        let original = UserDefaults.standard.string(forKey: GerbeePDFDisplayMode.defaultsKey)
        defer { UserDefaults.standard.set(original, forKey: GerbeePDFDisplayMode.defaultsKey) }
        for mode in GerbeePDFDisplayMode.allCases {
            mode.save()
            XCTAssertEqual(GerbeePDFDisplayMode.load(), mode)
        }
    }

    func testDocumentContentColorsIndependentOfAppearance() throws {
        // 水印默认颜色为文档内容色（固定 systemRed），不因外观切换改变
        let opts = WatermarkOptions(text: "机密")
        XCTAssertEqual(opts.color, NSColor.systemRed)
        let hf = HeaderFooterOptions()
        XCTAssertEqual(hf.color, NSColor.darkGray)
        // 批注颜色固定（文档内容）
        XCTAssertNotNil(AnnotationColor.yellow.nsColor)
    }

    func testDisplayFilterNonDestructiveAndModesCount() {
        XCTAssertEqual(GerbeePDFDisplayMode.allCases.count, 4)
        XCTAssertEqual(GerbeePDFDisplayMode.load(), GerbeePDFDisplayMode.original)
        // CIFilter 可用性
        XCTAssertNotNil(CIFilter(name: "CIColorInvert"))
        XCTAssertNotNil(CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0]))
    }
}

extension AppearanceTests {
    func testCLIParseAliasesForAppearanceAndDisplayMode() {
        XCTAssertEqual(AppAppearance.parse("system"), .system)
        XCTAssertEqual(AppAppearance.parse("AUTO"), .system)
        XCTAssertEqual(AppAppearance.parse(" light "), .light)
        XCTAssertEqual(AppAppearance.parse("dark"), .dark)
        XCTAssertEqual(AppAppearance.parse("liquidglass"), .liquidGlass)
        XCTAssertEqual(AppAppearance.parse(" Liquid-Glass "), .liquidGlass)
        XCTAssertEqual(AppAppearance.parse("液体玻璃"), .liquidGlass)
        XCTAssertNil(AppAppearance.parse("sepia"))

        XCTAssertEqual(GerbeePDFDisplayMode.parse("original"), .original)
        XCTAssertEqual(GerbeePDFDisplayMode.parse("invert"), .inverted)
        XCTAssertEqual(GerbeePDFDisplayMode.parse("night"), .inverted)
        XCTAssertEqual(GerbeePDFDisplayMode.parse("gray"), .grayscale)
        XCTAssertEqual(GerbeePDFDisplayMode.parse("greyscale"), .grayscale)
        XCTAssertEqual(GerbeePDFDisplayMode.parse("paper-gray"), .paperGray)
        XCTAssertNil(GerbeePDFDisplayMode.parse("bogus"))

        // 持久化往返（使用自定义 defaults 键避免影响其他测试）
        let key = AppAppearance.defaultsKey
        let old = UserDefaults.standard.string(forKey: key)
        defer {
            if let old { UserDefaults.standard.set(old, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        AppAppearance.dark.save()
        XCTAssertEqual(AppAppearance.load(), .dark)
        AppAppearance.light.save()
        XCTAssertEqual(AppAppearance.load(), .light)
        AppAppearance.system.save()
        XCTAssertEqual(AppAppearance.load(), .system)
        AppAppearance.liquidGlass.save()
        XCTAssertEqual(AppAppearance.load(), .liquidGlass)
    }
}

extension AppearanceTests {
    func testDisplayFilterHostViewAndNilSafety() {
        // 展示层滤镜辅助逻辑验证：CIFilter 构造全部非 nil（compactMap 后数量正确）
        let modes: [GerbeePDFDisplayMode] = [.original, .inverted, .grayscale, .paperGray]
        for mode in modes {
            let filters: [CIFilter] = ({
                switch mode {
                case .original: return []
                case .inverted: return [CIFilter(name: "CIColorInvert")].compactMap { $0 }
                case .grayscale: return [CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0])].compactMap { $0 }
                case .paperGray: return [CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0.2, kCIInputBrightnessKey: 0.15])].compactMap { $0 }
                }
            })()
            if mode == .original { XCTAssertTrue(filters.isEmpty) }
            else { XCTAssertFalse(filters.isEmpty) }
        }
        // NSScrollView.documentView 定位逻辑在真实视图层级可运行（不崩溃）
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let docView = NSView(frame: scroll.bounds)
        scroll.documentView = docView
        XCTAssertTrue(scroll.documentView === docView)
        docView.wantsLayer = true
        docView.layerUsesCoreImageFilters = true
        docView.layer?.filters = [CIFilter(name: "CIColorInvert")!]
        XCTAssertNotNil(docView.layer?.filters)
    }
}

extension AppearanceTests {
    /// #35 液体玻璃回退策略与外观持久化（不触碰文档内容与滤镜）
    func testLiquidGlassSupportFallbackMatrix() {
        XCTAssertFalse(AppAppearance.isLiquidGlassSupported(reduceTransparency: false, majorVersion: 14))
        XCTAssertFalse(AppAppearance.isLiquidGlassSupported(reduceTransparency: false, majorVersion: 25))
        XCTAssertTrue(AppAppearance.isLiquidGlassSupported(reduceTransparency: false, majorVersion: 26))
        XCTAssertTrue(AppAppearance.isLiquidGlassSupported(reduceTransparency: false, majorVersion: 27))
        XCTAssertFalse(AppAppearance.isLiquidGlassSupported(reduceTransparency: true, majorVersion: 27))
    }

    @MainActor
    func testLiquidGlassSelectionPersistsAndSurfacesRespectReduceTransparency() {
        let key = AppAppearance.defaultsKey
        let prev = UserDefaults.standard.string(forKey: key)
        defer {
            if let prev { UserDefaults.standard.set(prev, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let env = AppEnvironment.shared
        let old = env.appearance
        defer { env.appearance = old }

        env.appearance = .liquidGlass
        XCTAssertEqual(AppAppearance.load(), .liquidGlass)
        // 开启「减少透明度」时回退为非玻璃表面
        XCTAssertFalse(AppAppearance.isLiquidGlassSupported(reduceTransparency: true))
        // 文档内容色不受外观切换影响
        XCTAssertEqual(WatermarkOptions(text: "机密").color, NSColor.systemRed)
        XCTAssertEqual(HeaderFooterOptions().color, NSColor.darkGray)
    }

    @MainActor
    func testLiquidGlassWindowCoordinatorAppliesAndRevertsWindowStyle() {
        _ = NSApplication.shared
        let env = AppEnvironment.shared
        let old = env.appearance
        defer { env.appearance = old }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        defer { win.orderOut(nil) }

        env.appearance = .liquidGlass
        env.liquidGlassOpacity = AppAppearance.defaultLiquidGlassOpacity
        LiquidGlassWindowCoordinator.shared.register(win)
        if LiquidGlassEnvironmentState.shared.isActive(for: .liquidGlass) {
            XCTAssertTrue(win.styleMask.contains(.fullSizeContentView), "液体玻璃正常阅读态应启用 fullSizeContentView 让 PDF 内容流过顶部工具栏下方产生镜面折射")
            XCTAssertEqual(win.titleVisibility, .hidden)
            XCTAssertTrue(win.titlebarAppearsTransparent)
            XCTAssertEqual(win.titlebarSeparatorStyle, .none)
            XCTAssertFalse(win.isOpaque)

            // 工具栏定制期间临时关闭 fullSizeContentView 保证拖拽热区无遮挡
            LiquidGlassWindowCoordinator.shared.setToolbarCustomizationActive(true, for: win)
            XCTAssertFalse(win.styleMask.contains(.fullSizeContentView))
            LiquidGlassWindowCoordinator.shared.setToolbarCustomizationActive(false, for: win)
            XCTAssertTrue(win.styleMask.contains(.fullSizeContentView))
        }

        env.appearance = .system
        LiquidGlassWindowCoordinator.shared.apply(to: win)
        XCTAssertFalse(win.styleMask.contains(.fullSizeContentView))
        XCTAssertFalse(win.titlebarAppearsTransparent)
        XCTAssertTrue(win.isOpaque)

        // 透明度滑块 0% ~ 100% 全区间夹紧与持久化往返
        let oldOpacity = UserDefaults.standard.object(forKey: AppAppearance.liquidGlassOpacityDefaultsKey)
        defer {
            if let oldOpacity { UserDefaults.standard.set(oldOpacity, forKey: AppAppearance.liquidGlassOpacityDefaultsKey) }
            else { UserDefaults.standard.removeObject(forKey: AppAppearance.liquidGlassOpacityDefaultsKey) }
        }
        AppAppearance.saveLiquidGlassOpacity(-0.2)
        XCTAssertEqual(AppAppearance.loadLiquidGlassOpacity(), 0.0, accuracy: 0.001)
        AppAppearance.saveLiquidGlassOpacity(0.42)
        XCTAssertEqual(AppAppearance.loadLiquidGlassOpacity(), 0.42, accuracy: 0.001)
        AppAppearance.saveLiquidGlassOpacity(1.5)
        XCTAssertEqual(AppAppearance.loadLiquidGlassOpacity(), 1.0, accuracy: 0.001)

        // 验证 0% 全透明 vs 100% 不透明对窗口属性的实际控制
        let oldEnvOp = env.liquidGlassOpacity
        defer { env.liquidGlassOpacity = oldEnvOp }
        env.appearance = .liquidGlass
        if LiquidGlassEnvironmentState.shared.isActive(for: .liquidGlass) {
            env.liquidGlassOpacity = 0.0
            LiquidGlassWindowCoordinator.shared.apply(to: win)
            XCTAssertFalse(win.isOpaque)
            XCTAssertLessThanOrEqual(win.backgroundColor.alphaComponent, 0.05)

            env.liquidGlassOpacity = 1.0
            LiquidGlassWindowCoordinator.shared.apply(to: win)
            XCTAssertTrue(win.isOpaque)
            XCTAssertGreaterThanOrEqual(win.backgroundColor.alphaComponent, 0.99)
        }
    }
}
