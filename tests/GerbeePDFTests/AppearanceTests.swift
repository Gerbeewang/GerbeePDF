// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import AppKit
import SwiftUI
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
        let savedDefaults = AppearanceDefaultsSnapshot(keys: [GerbeePDFDisplayMode.defaultsKey])
        defer { savedDefaults.restore() }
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
        let savedDefaults = AppearanceDefaultsSnapshot(keys: [GerbeePDFDisplayMode.defaultsKey])
        defer { savedDefaults.restore() }
        UserDefaults.standard.removeObject(forKey: GerbeePDFDisplayMode.defaultsKey)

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

        // 真实持久键往返；保留原对象类型，原先不存在的键必须仍不存在。
        let savedDefaults = AppearanceDefaultsSnapshot(keys: [AppAppearance.defaultsKey])
        defer { savedDefaults.restore() }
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
        let savedState = AppearanceEnvironmentSnapshot()
        defer { savedState.restore() }
        let env = AppEnvironment.shared

        env.appearance = .liquidGlass
        XCTAssertEqual(AppAppearance.load(), .liquidGlass)
        // 开启「减少透明度」时回退为非玻璃表面。
        XCTAssertFalse(AppAppearance.isLiquidGlassSupported(reduceTransparency: true))
        // 文档内容色不受外观切换影响。
        XCTAssertEqual(WatermarkOptions(text: "机密").color, NSColor.systemRed)
        XCTAssertEqual(HeaderFooterOptions().color, NSColor.darkGray)
    }

    func testLiquidGlassOpacityClampingAndPersistence() {
        let key = AppAppearance.liquidGlassOpacityDefaultsKey
        let savedDefaults = AppearanceDefaultsSnapshot(keys: [key])
        defer { savedDefaults.restore() }
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key)
        XCTAssertEqual(AppAppearance.loadLiquidGlassOpacity(), 0.25, accuracy: 1e-12)

        let cases: [(Double, Double)] = [
            (-0.2, 0), (0, 0), (0.25, 0.25), (0.42, 0.42), (0.99, 0.99),
            (1, 1), (1.5, 1), (-Double.greatestFiniteMagnitude, 0),
            (Double.greatestFiniteMagnitude, 1), (.nan, 0.25), (.infinity, 0.25), (-.infinity, 0.25),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(AppAppearance.clampLiquidGlassOpacity(input), expected, accuracy: 1e-12, "input=\(input)")
            AppAppearance.saveLiquidGlassOpacity(input)
            XCTAssertNotNil(defaults.object(forKey: key))
            XCTAssertEqual(defaults.double(forKey: key), expected, accuracy: 1e-12)
            XCTAssertEqual(AppAppearance.loadLiquidGlassOpacity(), expected, accuracy: 1e-12)
        }
        // 旧版本或外部写入的非有限值也不得流入材质/窗口 alpha。
        for input in [Double.nan, .infinity, -.infinity] {
            defaults.set(input, forKey: key)
            XCTAssertEqual(AppAppearance.loadLiquidGlassOpacity(), 0.25, accuracy: 1e-12)
        }
    }

    func testLiquidGlassTintNormalizationAcceptsOnlySixASCIIHexDigits() {
        XCTAssertEqual(AppAppearance.liquidGlassTintDefaultsKey, "GerbeePDFLiquidGlassTintHex")
        XCTAssertEqual(AppAppearance.defaultCustomLiquidGlassTintHex, "#7FAAD4")
        let valid = [
            ("#7faad4", "#7FAAD4"), ("aB12eF", "#AB12EF"),
            (" \n #012abc\t ", "#012ABC"), ("000000", "#000000"), ("#FFFFFF", "#FFFFFF"),
        ]
        for (input, expected) in valid {
            XCTAssertEqual(AppAppearance.normalizeLiquidGlassTintHex(input), expected, "input=\(input)")
            XCTAssertEqual(AppAppearance.normalizeLiquidGlassTintHex(expected), expected, "规范化须幂等")
        }
        let invalid: [String?] = [
            nil, "", " \n\t", "#", "#FFF", "12345", "1234567", "#12345678", "##123456",
            "#GG0000", "0x123456", "12 3456", "12\n3456", "#１２３４５６", "#ＡＢＣＤＥＦ",
            "＃ABCDEF", "éABCDE", "abcde😀", "12345\u{0000}",
        ]
        for input in invalid {
            XCTAssertNil(AppAppearance.normalizeLiquidGlassTintHex(input), "input=\(String(describing: input))")
        }
    }

    func testLiquidGlassTintPersistenceAndClearing() {
        let key = AppAppearance.liquidGlassTintDefaultsKey
        let savedDefaults = AppearanceDefaultsSnapshot(keys: [key])
        defer { savedDefaults.restore() }
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key)
        XCTAssertNil(AppAppearance.loadLiquidGlassTintHex(), "缺省为系统色，而非预先写入自定义蓝色")

        for (input, expected) in [("7faaD4", "#7FAAD4"), (" \n #a1B2c3\t", "#A1B2C3"), ("000000", "#000000")] {
            AppAppearance.saveLiquidGlassTintHex(input)
            XCTAssertEqual(defaults.string(forKey: key), expected)
            XCTAssertEqual(AppAppearance.loadLiquidGlassTintHex(), expected)
        }
        defaults.set("ab12ef", forKey: key)
        XCTAssertEqual(AppAppearance.loadLiquidGlassTintHex(), "#AB12EF", "读取旧值也应规范化")
        defaults.set("#XYZXYZ", forKey: key)
        XCTAssertNil(AppAppearance.loadLiquidGlassTintHex())
        defaults.set(1234567, forKey: key)
        XCTAssertNil(AppAppearance.loadLiquidGlassTintHex())

        let clearedValues: [String?] = [nil, "", "#FFF", "#12345678", "GGGGGG", "１２３４５６"]
        for input in clearedValues {
            AppAppearance.saveLiquidGlassTintHex("#112233")
            AppAppearance.saveLiquidGlassTintHex(input)
            XCTAssertNil(defaults.object(forKey: key), "非法值/nil 应删键，不得存空串或默认自定义色")
            XCTAssertNil(AppAppearance.loadLiquidGlassTintHex())
        }
    }

    func testLiquidGlassProfileEndpointsClampingAndAccessibility() {
        // 显式传入辅助功能状态；系统实际开关不能跳过核心数值断言。
        for contrast in [false, true] {
            for reduceTransparency in [false, true] {
                let zero = LiquidGlassProfile(opacity: 0, increaseContrast: contrast, reduceTransparency: reduceTransparency)
                let one = LiquidGlassProfile(opacity: 1, increaseContrast: contrast, reduceTransparency: reduceTransparency)
                XCTAssertEqual(zero.opacity, 0)
                XCTAssertEqual(one.opacity, 1)
                XCTAssertEqual(zero.backgroundOpacity, reduceTransparency ? 1 : (contrast ? 0.38 : 0.18), accuracy: 1e-12)
                XCTAssertEqual(one.backgroundOpacity, 1, accuracy: 1e-12)
                XCTAssertEqual(zero.materialOpacity, reduceTransparency ? 0 : 1, accuracy: 1e-12)
                XCTAssertEqual(one.materialOpacity, 0, accuracy: 1e-12)
                XCTAssertEqual(zero.tintOpacity, 0.18, accuracy: 1e-12)
                XCTAssertEqual(one.tintOpacity, 0.5, accuracy: 1e-12)
                for profile in [zero, one] {
                    XCTAssertEqual(profile.borderOpacity, contrast ? 0.35 : 0.14, accuracy: 1e-12)
                    XCTAssertEqual(profile.borderWidth, contrast ? 1.4 : 1, accuracy: 1e-12)
                }
                XCTAssertEqual(LiquidGlassProfile(opacity: -1, increaseContrast: contrast, reduceTransparency: reduceTransparency), zero)
                XCTAssertEqual(LiquidGlassProfile(opacity: 2, increaseContrast: contrast, reduceTransparency: reduceTransparency), one)
                let defaultProfile = LiquidGlassProfile(opacity: 0.25, increaseContrast: contrast, reduceTransparency: reduceTransparency)
                for input in [Double.nan, .infinity, -.infinity] {
                    XCTAssertEqual(LiquidGlassProfile(opacity: input, increaseContrast: contrast, reduceTransparency: reduceTransparency), defaultProfile)
                }
            }
        }
        XCTAssertEqual(LiquidGlassProfile(opacity: 0.5), LiquidGlassProfile(opacity: 0.5, increaseContrast: false, reduceTransparency: false))
    }

    func testLiquidGlassProfileDenseSamplingIsMonotoneAndContinuousAcrossOldThresholds() {
        let steps = 1000
        let tolerance = 1e-12
        for contrast in [false, true] {
            let floor = contrast ? 0.38 : 0.18
            for reduceTransparency in [false, true] {
                var previous = LiquidGlassProfile(opacity: 0, increaseContrast: contrast, reduceTransparency: reduceTransparency)
                for index in 0...steps {
                    let opacity = Double(index) / Double(steps)
                    let progress = opacity * opacity * (3 - 2 * opacity)
                    let profile = LiquidGlassProfile(opacity: opacity, increaseContrast: contrast, reduceTransparency: reduceTransparency)
                    let context = "p=\(opacity), contrast=\(contrast), reduceTransparency=\(reduceTransparency)"
                    XCTAssertEqual(profile.opacity, opacity, accuracy: tolerance, context)
                    XCTAssertEqual(profile.backgroundOpacity, reduceTransparency ? 1 : floor + (1 - floor) * progress, accuracy: tolerance, context)
                    XCTAssertEqual(profile.materialOpacity, reduceTransparency ? 0 : 1 - progress, accuracy: tolerance, context)
                    XCTAssertEqual(profile.tintOpacity, 0.18 + 0.32 * progress, accuracy: tolerance, context)
                    XCTAssertEqual(profile.borderOpacity, contrast ? 0.35 : 0.14, accuracy: tolerance, context)
                    XCTAssertEqual(profile.borderWidth, contrast ? 1.4 : 1, accuracy: tolerance, context)
                    for value in [profile.backgroundOpacity, profile.materialOpacity, profile.tintOpacity] {
                        XCTAssertTrue(value.isFinite && (0...1).contains(value), context)
                    }
                    XCTAssertGreaterThanOrEqual(profile.backgroundOpacity, previous.backgroundOpacity - tolerance, context)
                    XCTAssertLessThanOrEqual(profile.materialOpacity, previous.materialOpacity + tolerance, context)
                    XCTAssertGreaterThanOrEqual(profile.tintOpacity, previous.tintOpacity - tolerance, context)
                    // smoothstep 的最大斜率为 1.5；相邻样本不得突变。
                    let maximumStep = 1.5 / Double(steps) + tolerance
                    XCTAssertLessThanOrEqual(abs(profile.backgroundOpacity - previous.backgroundOpacity), maximumStep, context)
                    XCTAssertLessThanOrEqual(abs(profile.materialOpacity - previous.materialOpacity), maximumStep, context)
                    XCTAssertLessThanOrEqual(abs(profile.tintOpacity - previous.tintOpacity), maximumStep, context)
                    previous = profile
                }
                // 旧底衬/材质/标题栏分支点及端点，额外做微小邻域检验。
                let epsilon = 1e-6
                for threshold in [0.0, 0.01, 0.02, 0.65, 0.85, 0.98, 0.99, 1.0] {
                    let profiles = [-epsilon, 0, epsilon].map {
                        LiquidGlassProfile(opacity: threshold + $0, increaseContrast: contrast, reduceTransparency: reduceTransparency)
                    }
                    for index in 1..<profiles.count {
                        let before = profiles[index - 1]
                        let after = profiles[index]
                        let bound = 1.5 * (after.opacity - before.opacity) + tolerance
                        XCTAssertLessThanOrEqual(abs(after.backgroundOpacity - before.backgroundOpacity), bound, "threshold=\(threshold)")
                        XCTAssertLessThanOrEqual(abs(after.materialOpacity - before.materialOpacity), bound, "threshold=\(threshold)")
                        XCTAssertLessThanOrEqual(abs(after.tintOpacity - before.tintOpacity), bound, "threshold=\(threshold)")
                    }
                }
            }
        }
    }

    @MainActor
    func testLiquidGlassEnvironmentNormalizesAndNotifiesSynchronously() {
        let savedState = AppearanceEnvironmentSnapshot()
        defer { savedState.restore() }
        let env = AppEnvironment.shared
        let changes = AppearanceChangeRecorder()
        let observer = NotificationCenter.default.addObserver(forName: .gerbeeAppearanceChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { changes.count += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        var previousCount = changes.count
        let opacityCases: [(Double, Double)] = [(-0.2, 0), (0.42, 0.42), (1.5, 1), (.nan, 0.25), (.infinity, 0.25), (-.infinity, 0.25)]
        for (input, expected) in opacityCases {
            env.liquidGlassOpacity = input
            XCTAssertEqual(env.liquidGlassOpacity, expected, accuracy: 1e-12)
            XCTAssertEqual(AppAppearance.loadLiquidGlassOpacity(), expected, accuracy: 1e-12)
            XCTAssertGreaterThan(changes.count, previousCount, "opacity didSet 必须同步通知，不等下一轮 runloop")
            previousCount = changes.count
        }
        let tintCases: [(String?, String?)] = [("ab12ef", "#AB12EF"), (" #7faaD4\n", "#7FAAD4"), ("#FFF", nil), ("#112233", "#112233"), (nil, nil)]
        for (input, expected) in tintCases {
            env.liquidGlassTintHex = input
            XCTAssertEqual(env.liquidGlassTintHex, expected)
            XCTAssertEqual(AppAppearance.loadLiquidGlassTintHex(), expected)
            if expected == nil { XCTAssertNil(UserDefaults.standard.object(forKey: AppAppearance.liquidGlassTintDefaultsKey)) }
            XCTAssertGreaterThan(changes.count, previousCount, "颜色 didSet 必须同步通知")
            previousCount = changes.count
        }
    }

    @MainActor
    func testLiquidGlassResetRestoresSystemTintAndDefaultOpacity() {
        let savedState = AppearanceEnvironmentSnapshot()
        defer { savedState.restore() }
        let env = AppEnvironment.shared
        env.appearance = .liquidGlass
        env.liquidGlassOpacity = 0.73
        env.liquidGlassTintHex = "abcdef"
        XCTAssertEqual(env.liquidGlassTintHex, "#ABCDEF")

        env.resetLiquidGlassAppearance()
        XCTAssertEqual(env.appearance, .liquidGlass, "恢复玻璃参数不能切走当前外观")
        XCTAssertEqual(env.liquidGlassOpacity, 0.25, accuracy: 1e-12)
        XCTAssertEqual(AppAppearance.loadLiquidGlassOpacity(), 0.25, accuracy: 1e-12)
        XCTAssertNil(env.liquidGlassTintHex)
        XCTAssertNil(AppAppearance.loadLiquidGlassTintHex())
        XCTAssertNil(UserDefaults.standard.object(forKey: AppAppearance.liquidGlassTintDefaultsKey))
    }

    func testLiquidGlassPaletteUsesResolvedSystemColorsForMissingOrInvalidTint() throws {
        for name in appearanceTestNames {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for contrast in [false, true] {
                let invalid: [String?] = [nil, "", "#FFF", "#12345678", "GGGGGG", "１２３４５６"]
                for tint in invalid {
                    let color = LiquidGlassPalette.backgroundColor(tintHex: tint, appearance: appearance, increaseContrast: contrast)
                    try assertAppearanceColorsEqual(color, .windowBackgroundColor, appearance: appearance)
                    try assertAppearanceColorsEqual(LiquidGlassPalette.dynamicColor(tintHex: tint, increaseContrast: contrast), color, appearance: appearance)
                }
            }
        }
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let lightBackground = try appearanceSRGB(LiquidGlassPalette.backgroundColor(tintHex: nil, appearance: light), appearance: light)
        let darkBackground = try appearanceSRGB(LiquidGlassPalette.backgroundColor(tintHex: nil, appearance: dark), appearance: dark)
        XCTAssertGreaterThan(appearanceLuminance(appearanceComponents(lightBackground)), appearanceLuminance(appearanceComponents(darkBackground)))
    }

    func testLiquidGlassCustomTintUsesSRGBWithoutRoundTripDrift() throws {
        for hex in ["#000000", "#FFFFFF", "#FF0000", "#00FF00", "#0000FF", "#7FAAD4", "#808080", "#ABCDEF"] {
            var current = hex
            for _ in 0..<10 {
                let color = try XCTUnwrap(LiquidGlassPalette.customTintColor(tintHex: current)?.usingColorSpace(.sRGB))
                let value = try XCTUnwrap(UInt32(hex.dropFirst(), radix: 16))
                let expected = [Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255]
                for (actual, expected) in zip(appearanceComponents(color), expected) {
                    XCTAssertEqual(actual, expected, accuracy: 1e-6, hex)
                }
                XCTAssertEqual(color.alphaComponent, 1)
                let channels = appearanceComponents(color).map { Int(round($0 * 255)) }
                current = String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2])
                XCTAssertEqual(current, hex, "颜色选择器重复读取/保存不能逐次漂移")
            }
        }
        for invalid: String? in [nil, "", "#FFF", "#12345678", "GGGGGG", "１２３４５６"] {
            XCTAssertNil(LiquidGlassPalette.customTintColor(tintHex: invalid))
        }
    }

    func testLiquidGlassCustomTintMixingPreservesSystemLabelContrast() throws {
        // 不用黑/白替代系统前景色；必须在指定 appearance 下解析带 alpha 的真实 labelColor。
        let tints: [(String, [Double])] = [
            ("#000000", [0, 0, 0]), ("#FFFFFF", [1, 1, 1]),
            ("#FF0000", [1, 0, 0]), ("#00FF00", [0, 1, 0]), ("#0000FF", [0, 0, 1]),
            ("#FFFF00", [1, 1, 0]), ("#00FFFF", [0, 1, 1]), ("#FF00FF", [1, 0, 1]),
            (" 7faaD4\n", [127.0 / 255, 170.0 / 255, 212.0 / 255]), ("#808080", [128.0 / 255, 128.0 / 255, 128.0 / 255]),
        ]
        for name in appearanceTestNames {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            let neutral = try appearanceSRGB(.windowBackgroundColor, appearance: appearance)
            let label = try appearanceSRGB(.labelColor, appearance: appearance)
            let neutralComponents = appearanceComponents(neutral)
            let systemContrast = appearanceContrast(background: neutral, foreground: label)
            for contrast in [false, true] {
                let maximumAmount = contrast ? 0.18 : 0.35
                let targetContrast = min(contrast ? 7.0 : 4.5, systemContrast)
                for (hex, tintComponents) in tints {
                    let context = "appearance=\(name.rawValue), contrast=\(contrast), tint=\(hex)"
                    let candidateComponents = zip(neutralComponents, tintComponents).map { base, tint in
                        base * (1 - maximumAmount) + tint * maximumAmount
                    }
                    let candidate = NSColor(srgbRed: CGFloat(candidateComponents[0]), green: CGFloat(candidateComponents[1]), blue: CGFloat(candidateComponents[2]), alpha: 1)
                    let actual = try appearanceSRGB(LiquidGlassPalette.backgroundColor(tintHex: hex, appearance: appearance, increaseContrast: contrast), appearance: appearance)
                    let actualComponents = appearanceComponents(actual)
                    XCTAssertEqual(actual.alphaComponent, 1, accuracy: 1e-6, context)
                    XCTAssertGreaterThanOrEqual(appearanceContrast(background: actual, foreground: label) + 1e-5, targetContrast, context)
                    if appearanceContrast(background: candidate, foreground: label) >= targetContrast {
                        // 未触发 WCAG 保护时，仍必须精确使用最大混色比例。
                        for channel in 0..<3 {
                            XCTAssertEqual(actualComponents[channel], candidateComponents[channel], accuracy: 1e-6, context)
                        }
                    } else {
                        // 保护只能沿原中性色→自定义色线段减量，不能换色或通道各自截断。
                        let channel = (0..<3).max { abs(tintComponents[$0] - neutralComponents[$0]) < abs(tintComponents[$1] - neutralComponents[$1]) }!
                        let delta = tintComponents[channel] - neutralComponents[channel]
                        XCTAssertGreaterThan(abs(delta), 1e-9, context)
                        let amount = (actualComponents[channel] - neutralComponents[channel]) / delta
                        XCTAssertGreaterThanOrEqual(amount, -1e-6, context)
                        XCTAssertLessThanOrEqual(amount, maximumAmount + 1e-6, context)
                        for channel in 0..<3 {
                            XCTAssertEqual(actualComponents[channel], neutralComponents[channel] + (tintComponents[channel] - neutralComponents[channel]) * amount, accuracy: 1e-6, context)
                        }
                    }
                    let labelLuminance = appearanceLuminance(appearanceComponents(label))
                    let actualLuminance = appearanceLuminance(actualComponents)
                    if appearanceLuminance(neutralComponents) >= labelLuminance {
                        XCTAssertGreaterThanOrEqual(actualLuminance, labelLuminance, context)
                    } else {
                        XCTAssertLessThanOrEqual(actualLuminance, labelLuminance, context)
                    }
                    try assertAppearanceColorsEqual(LiquidGlassPalette.dynamicColor(tintHex: hex, increaseContrast: contrast), actual, appearance: appearance)
                }
            }
        }
    }

    @MainActor
    func testLiquidGlassWindowCoordinatorAppliesAndRevertsWindowStyle() throws {
        let savedState = AppearanceEnvironmentSnapshot()
        defer { savedState.restore() }
        let env = AppEnvironment.shared
        let coordinator = LiquidGlassWindowCoordinator.shared
        let win = makeAppearanceWindow()
        let toolbar = win.toolbar
        let contentView = win.contentView
        defer {
            coordinator.setToolbarCustomizationActive(false, for: win)
            win.orderOut(nil)
            win.close()
        }
        env.appearance = .system
        env.liquidGlassOpacity = 0.25
        env.liquidGlassTintHex = nil
        coordinator.register(win)
        try assertAppearanceWindow(win)

        env.appearance = .liquidGlass
        // 0% 是可读的最低底色，不再全透明；99% 及 nextDown(1) 不能提前切为 opaque。
        for opacity in [0.0, 0.01, 0.02, 0.25, 0.65, 0.85, 0.98, 0.99, Double(1).nextDown, 1.0] {
            env.liquidGlassOpacity = opacity
            try assertAppearanceWindow(win)
            coordinator.setToolbarCustomizationActive(true, for: win)
            try assertAppearanceWindow(win, customizing: true)
            coordinator.setToolbarCustomizationActive(false, for: win)
            try assertAppearanceWindow(win)
            XCTAssertTrue(win.toolbar === toolbar, "透明度与定制状态不能替换原生 NSToolbar")
            XCTAssertTrue(win.contentView === contentView, "连续调节不能重建窗口内容")
        }
        // 非玻璃外观与辅助功能回退都应恢复实底/标准标题栏，而不是残留着色或透明 alpha。
        for appearance in [AppAppearance.system, .light, .dark] {
            env.appearance = appearance
            try assertAppearanceWindow(win)
            XCTAssertTrue(win.toolbar === toolbar)
            XCTAssertTrue(win.contentView === contentView)
        }
        coordinator.apply(to: win)
        try assertAppearanceWindow(win)
    }

    @MainActor
    func testLiquidGlassWindowUpdatesAndAccessibilityFallbackWithExplicitOptions() throws {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 else {
            throw XCTSkip("原生玻璃窗口需要 macOS 26+；低版本仍运行数值与回退测试")
        }
        let savedState = AppearanceEnvironmentSnapshot()
        defer { savedState.restore() }
        let env = AppEnvironment.shared
        for reduceTransparency in [false, true] {
            for increaseContrast in [false, true] {
                let coordinator = LiquidGlassWindowCoordinator(accessibilityOptions: {
                    (reduceTransparency, increaseContrast)
                })
                let windows = [makeAppearanceWindow(), makeAppearanceWindow()]
                defer { for window in windows { window.orderOut(nil); window.close() } }
                env.appearance = .system
                for window in windows { coordinator.register(window) }
                env.appearance = .liquidGlass
                // 显式覆盖辅助功能输入，确保玻璃主分支不会因本机设置而仅验证到实底回退。
                for opacity in [0.0, 0.25, 0.65, 0.85, 0.99, Double(1).nextDown, 1.0] {
                    env.liquidGlassOpacity = opacity
                    for tint in [nil, "#FF0000", "#FFFFFF", "#000000", "#7FAAD4"] as [String?] {
                        env.liquidGlassTintHex = tint
                        for window in windows {
                            try assertAppearanceWindow(window, active: !reduceTransparency, increaseContrast: increaseContrast)
                        }
                    }
                }
                coordinator.setToolbarCustomizationActive(true, for: windows[0])
                try assertAppearanceWindow(windows[0], customizing: true, active: !reduceTransparency, increaseContrast: increaseContrast)
                try assertAppearanceWindow(windows[1], active: !reduceTransparency, increaseContrast: increaseContrast)
                coordinator.setToolbarCustomizationActive(false, for: windows[0])
                env.appearance = .system
                for window in windows { try assertAppearanceWindow(window, active: false, increaseContrast: increaseContrast) }
            }
        }
    }

    @MainActor
    func testLiquidGlassSettingsSynchronizeRegisteredWindowsImmediately() throws {
        let savedState = AppearanceEnvironmentSnapshot()
        defer { savedState.restore() }
        let env = AppEnvironment.shared
        let coordinator = LiquidGlassWindowCoordinator.shared
        let first = makeAppearanceWindow()
        let second = makeAppearanceWindow()
        defer {
            for window in [first, second] {
                coordinator.setToolbarCustomizationActive(false, for: window)
                window.orderOut(nil)
                window.close()
            }
        }
        env.appearance = .system
        env.liquidGlassOpacity = 0.25
        env.liquidGlassTintHex = nil
        for window in [first, second] {
            coordinator.register(window)
            try assertAppearanceWindow(window)
        }

        // 注册后只改共享环境，不手动 apply、不 sleep、不泵 runloop。
        env.appearance = .liquidGlass
        for window in [first, second] { try assertAppearanceWindow(window) }
        for opacity in [0.0, 0.42, 0.99, 1.0] {
            env.liquidGlassOpacity = opacity
            for window in [first, second] { try assertAppearanceWindow(window) }
        }
        for tint in ["#FF7F00", "#FFFFFF", "#000000", "#204060"] {
            env.liquidGlassTintHex = tint
            for window in [first, second] { try assertAppearanceWindow(window) }
        }

        coordinator.setToolbarCustomizationActive(true, for: first)
        try assertAppearanceWindow(first, customizing: true)
        try assertAppearanceWindow(second)
        env.liquidGlassOpacity = 0.6
        try assertAppearanceWindow(first, customizing: true)
        try assertAppearanceWindow(second)
        env.liquidGlassTintHex = "#ABCDEF"
        try assertAppearanceWindow(first, customizing: true)
        try assertAppearanceWindow(second)
        coordinator.setToolbarCustomizationActive(false, for: first)
        try assertAppearanceWindow(first)
        try assertAppearanceWindow(second)

        env.resetLiquidGlassAppearance()
        XCTAssertNil(env.liquidGlassTintHex)
        XCTAssertEqual(env.liquidGlassOpacity, 0.25, accuracy: 1e-12)
        for window in [first, second] { try assertAppearanceWindow(window) }
        for appearance in [AppAppearance.dark, .liquidGlass, .system] {
            env.appearance = appearance
            for window in [first, second] { try assertAppearanceWindow(window) }
        }
    }

    @MainActor
    func testTopBarAndViewportStayStrictlySeparatedAcrossHostsWidthsAndScroll() throws {
        let savedState = AppearanceEnvironmentSnapshot()
        defer { savedState.restore() }
        let env = AppEnvironment.shared

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-top-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let pdfURL = tmpDir.appendingPathComponent("sample.pdf")
        try makeMultiPageLayoutPDF(at: pdfURL, pageCount: 4)

        func findViewport(in root: NSView?) -> PDFViewportContainerView? {
            guard let root else { return nil }
            if let vp = root as? PDFViewportContainerView { return vp }
            for sub in root.subviews {
                if let found = findViewport(in: sub) { return found }
            }
            return nil
        }
        func findScroll(in root: NSView?) -> NSScrollView? {
            guard let root else { return nil }
            if let sv = root as? NSScrollView { return sv }
            for sub in root.subviews {
                if let found = findScroll(in: sub) { return found }
            }
            return nil
        }
        func waitUntilReady(_ label: String, timeout: TimeInterval = 5.0, condition: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return }
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            XCTAssertTrue(condition(), label)
        }
        func verifyHost(name: String, useHostingController: Bool) throws {
            let model = WorkspaceWindowModel(isMain: false)
            let state = AppState()
            state.open(url: pdfURL)
            let doc = try XCTUnwrap(state.document)
            model.append(DocumentTab(state: state), activate: true)
            defer { state.dispose() }

            let root = WorkspaceShellView(windowModel: model)
                .environmentObject(WorkspaceCoordinator.shared)
                .environmentObject(env)
                .environmentObject(UpdateChecker.shared)

            let win = NSWindow(
                contentRect: NSRect(x: 80, y: 120, width: 1280, height: 840),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.isReleasedWhenClosed = false
            win.titleVisibility = .hidden
            win.minSize = NSSize(width: 640, height: 520)
            win.toolbarStyle = .unified
            win.toolbar = NSToolbar(identifier: "test.topLayout.\(UUID().uuidString)")
            if useHostingController {
                let hc = NSHostingController(rootView: root)
                hc.sizingOptions = [.minSize]
                win.contentViewController = hc
                win.setContentSize(NSSize(width: 1280, height: 840))
            } else {
                win.contentView = NSHostingView(rootView: root)
            }
            defer {
                LiquidGlassWindowCoordinator.shared.setToolbarCustomizationActive(false, for: win)
                win.orderOut(nil)
                win.close()
            }
            LiquidGlassWindowCoordinator.shared.register(win)

            for appearance in [AppAppearance.liquidGlass, .system] {
                env.appearance = appearance
                for opacity in (appearance == .liquidGlass ? [0.0, 0.25, 1.0] : [0.25]) {
                    env.liquidGlassOpacity = opacity
                    for width in [CGFloat(1280), 760, 640] {
                        win.setContentSize(NSSize(width: width, height: 760))
                        try waitUntilReady("\(name) \(appearance) w=\(width) 视口与标签区就绪") {
                            win.contentView?.superview?.layoutSubtreeIfNeeded()
                            win.contentView?.layoutSubtreeIfNeeded()
                            return model.tabBarGeometry.stripFrameInWindow(win) != nil
                                && findViewport(in: win.contentView) != nil
                        }
                        let strip = try XCTUnwrap(model.tabBarGeometry.stripFrameInWindow(win))
                        let vp = try XCTUnwrap(findViewport(in: win.contentView))
                        let vpFrame = vp.convert(vp.bounds, to: nil)
                        let layoutRect = win.contentLayoutRect
                        XCTAssertGreaterThan(strip.width, 80, "\(name) w=\(width) 标签区必须保留正宽度")
                        XCTAssertLessThanOrEqual(strip.maxY, layoutRect.maxY + 1.5, "\(name) w=\(width) 标签行必须位于工具栏下方")
                        XCTAssertLessThanOrEqual(vpFrame.maxY, strip.minY + 1.5, "\(name) w=\(width) PDF 视口顶部不得进入标签行")
                        XCTAssertTrue(vp.clipsToBounds)
                        XCTAssertEqual(vp.layer?.masksToBounds, true)
                        if let sv = findScroll(in: vp.pdfView) {
                            XCTAssertEqual(sv.contentInsets.top, 0, accuracy: 0.5, "\(name) 禁止再注入伪顶部留白")
                            if let p3 = doc.page(at: 2) {
                                vp.pdfView.go(to: p3)
                                vp.layoutSubtreeIfNeeded()
                                let scrolledVP = vp.convert(vp.bounds, to: nil)
                                XCTAssertLessThanOrEqual(scrolledVP.maxY, strip.minY + 1.5, "\(name) 滚动到中页后视口顶部仍不得越界")
                                XCTAssertEqual(sv.contentInsets.top, 0, accuracy: 0.5)
                            }
                        }
                    }
                }
            }
        }

        try verifyHost(name: "NSHostingController", useHostingController: true)
        try verifyHost(name: "NSHostingView", useHostingController: false)
    }

    func testTabDropResolutionUsesVisibleStripAndExcludesRightControls() {
        let strip = CGRect(x: 12, y: 740, width: 500, height: 34)
        let idA = UUID(), idB = UUID(), idC = UUID(), idD = UUID()
        let tabs: [(id: UUID, frame: CGRect)] = [
            (idA, CGRect(x: -120, y: 742, width: 100, height: 30)), // 完全滚出左侧
            (idB, CGRect(x: 20, y: 742, width: 140, height: 30)),   // midX = 90
            (idC, CGRect(x: 170, y: 742, width: 140, height: 30)),  // midX = 240
            (idD, CGRect(x: 320, y: 742, width: 240, height: 30)),  // 被右侧裁成 [320, 512]，visible midX = 416
        ]

        // 右侧按钮区、工具栏上方、正文下方一律不算标签落区
        XCTAssertNil(TabBarGeometryTracker.resolveTabDrop(windowPoint: NSPoint(x: 620, y: 756), stripFrame: strip, tabFrames: tabs))
        XCTAssertNil(TabBarGeometryTracker.resolveTabDrop(windowPoint: NSPoint(x: 200, y: 790), stripFrame: strip, tabFrames: tabs))
        XCTAssertNil(TabBarGeometryTracker.resolveTabDrop(windowPoint: NSPoint(x: 200, y: 700), stripFrame: strip, tabFrames: tabs))
        // 可见标签内按 visible midX 定位插入槽位
        XCTAssertEqual(TabBarGeometryTracker.resolveTabDrop(windowPoint: NSPoint(x: 40, y: 756), stripFrame: strip, tabFrames: tabs), 1)
        XCTAssertEqual(TabBarGeometryTracker.resolveTabDrop(windowPoint: NSPoint(x: 160, y: 756), stripFrame: strip, tabFrames: tabs), 2)
        XCTAssertEqual(TabBarGeometryTracker.resolveTabDrop(windowPoint: NSPoint(x: 380, y: 756), stripFrame: strip, tabFrames: tabs), 3)
        XCTAssertEqual(TabBarGeometryTracker.resolveTabDrop(windowPoint: NSPoint(x: 460, y: 756), stripFrame: strip, tabFrames: tabs), 4)
        // 空标签列表落在 strip 内返回 0
        XCTAssertEqual(TabBarGeometryTracker.resolveTabDrop(windowPoint: NSPoint(x: 80, y: 756), stripFrame: strip, tabFrames: []), 0)
    }

    private func makeMultiPageLayoutPDF(at url: URL, pageCount: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "AppearanceTests", code: 1)
        }
        for _ in 0..<pageCount {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(box)
            ctx.setFillColor(NSColor.yellow.cgColor)
            ctx.fill(CGRect(x: 40, y: 700, width: 500, height: 40))
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }
}

extension AppearanceTests {
    @MainActor
    func testLiquidGlassTintPickerPreservesSRGBWithoutAlpha() throws {
        var tintHex: String? = "#3A7BD5"
        let binding = Binding<String?>(get: { tintHex }, set: { tintHex = $0 })
        let coordinator = LiquidGlassTintPicker.Coordinator(tintHex: binding)
        let well = LiquidGlassTintColorWell(frame: .zero)
        XCTAssertFalse(well.supportsAlpha)
        well.target = coordinator
        well.action = #selector(LiquidGlassTintPicker.Coordinator.colorChanged(_:))

        for _ in 0..<3 {
            well.color = try XCTUnwrap(LiquidGlassPalette.customTintColor(tintHex: tintHex))
            XCTAssertEqual(well.color.colorSpace, .sRGB)
            coordinator.colorChanged(well)
            XCTAssertEqual(tintHex, "#3A7BD5")
        }
        well.color = NSColor(srgbRed: 58.0 / 255, green: 123.0 / 255, blue: 213.0 / 255, alpha: 0.2)
        coordinator.colorChanged(well)
        XCTAssertEqual(tintHex, "#3A7BD5", "玻璃色只持久化 sRGB 三通道，不接受 Alpha")
        LiquidGlassTintPicker.dismantleNSView(well, coordinator: coordinator)
        XCTAssertFalse(well.isActive)
        XCTAssertNil(well.target)
        XCTAssertNil(well.action)
    }

    @MainActor
    func testLiquidGlassTintWellReactivationHidesAlphaWithoutAffectingOtherWells() throws {
        let fixture = AppearanceTintPickerEventFixture()
        defer { fixture.cleanup() }
        try fixture.prepare()
        let tintWell = try XCTUnwrap(fixture.tintWell)
        let contentWell = try XCTUnwrap(fixture.contentWell)

        // 通过真实 SwiftUI 宿主命中色井外框，不直接调用 mouseDown/activate。
        // 首次打开 + 连续三次 Cmd+W 重开；中间不手动 deactivate，保留原生关闭后的状态。
        for opening in 0...3 {
            try fixture.clickOuterFrame(of: tintWell)
            XCTAssertTrue(fixture.panel.isVisible, "opening=\(opening)")
            XCTAssertTrue(tintWell.isActive, "opening=\(opening)")
            XCTAssertFalse(tintWell.supportsAlpha, "opening=\(opening)")
            XCTAssertFalse(fixture.panel.showsAlpha, "鼠标跟踪处理完成后不能重新出现 Alpha；opening=\(opening)")
            try fixture.closePanelUsingCommandW()
        }

        // 与真正允许 Alpha 的原生色井交替，不能靠全局关闭 Alpha 让玻璃色井测试通过。
        for _ in 0..<3 {
            try fixture.clickOuterFrame(of: contentWell)
            XCTAssertTrue(fixture.panel.isVisible)
            XCTAssertTrue(contentWell.isActive)
            XCTAssertTrue(contentWell.supportsAlpha)
            XCTAssertTrue(fixture.panel.showsAlpha, "玻璃选色器不能污染文档颜色控件")
            XCTAssertFalse(tintWell.isActive)

            try fixture.clickOuterFrame(of: tintWell)
            XCTAssertTrue(fixture.panel.isVisible)
            XCTAssertTrue(tintWell.isActive)
            XCTAssertFalse(tintWell.supportsAlpha)
            XCTAssertFalse(fixture.panel.showsAlpha)
            XCTAssertFalse(contentWell.isActive)
        }
        try fixture.clickOuterFrame(of: contentWell)
        XCTAssertTrue(contentWell.supportsAlpha)
        XCTAssertTrue(fixture.panel.showsAlpha, "最后切回允许 Alpha 的色井仍须恢复滑块")
    }

    @MainActor
    func testLiquidGlassTintPickerHostedDismantleClearsActiveWellWithoutAffectingAlphaWell() throws {
        let fixture = AppearanceTintPickerEventFixture()
        defer { fixture.cleanup() }
        try fixture.prepare()
        let tintWell = try XCTUnwrap(fixture.tintWell)
        let contentWell = try XCTUnwrap(fixture.contentWell)
        let coordinator = try XCTUnwrap(tintWell.target as? LiquidGlassTintPicker.Coordinator)
        XCTAssertNotNil(tintWell.action)
        try fixture.clickOuterFrame(of: tintWell)
        XCTAssertTrue(tintWell.isActive)
        XCTAssertFalse(fixture.panel.showsAlpha)

        // 由 SwiftUI 真正移除 representable，不能手动调用 dismantle 冒充生命周期回归。
        let savedTint = fixture.value.tintHex
        fixture.removeTintPicker()
        try fixture.waitUntil("移除宿主后应完成色井拆卸并清理原生连接") {
            tintWell.window == nil && !tintWell.isActive && tintWell.target == nil && tintWell.action == nil
        }
        XCTAssertNil(tintWell.window)
        XCTAssertFalse(tintWell.isActive)
        XCTAssertNil(tintWell.target)
        XCTAssertNil(tintWell.action)
        XCTAssertEqual(coordinator.tintHex.wrappedValue, savedTint)

        try fixture.clickOuterFrame(of: contentWell)
        fixture.panel.color = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 0.35)
        try fixture.waitForCallbacks()
        XCTAssertTrue(fixture.panel.isVisible)
        XCTAssertTrue(contentWell.isActive)
        XCTAssertTrue(contentWell.supportsAlpha)
        XCTAssertTrue(fixture.panel.showsAlpha, "拆卸后的玻璃色井不能再改写其他控件正在使用的共享面板")
        XCTAssertFalse(tintWell.isActive)
        XCTAssertEqual(fixture.value.tintHex, savedTint, "拆卸后面板改色不得再回写玻璃颜色绑定")
    }
}

// MARK: - 真实色井鼠标 / 响应链事件宿主

@MainActor
private final class AppearanceTintPickerTestValue: ObservableObject {
    @Published var tintHex: String? = "#3A7BD5"
    @Published var showsTintPicker = true
}

private struct AppearanceTintPickerEventHost: View {
    @ObservedObject var value: AppearanceTintPickerTestValue

    var body: some View {
        HStack(spacing: 24) {
            if value.showsTintPicker {
                LiquidGlassTintPicker(tintHex: $value.tintHex)
                    .frame(width: 44, height: 24)
            }
            AppearanceAlphaColorWell()
                .frame(width: 44, height: 24)
        }
        .padding(28)
        .frame(width: 240, height: 100)
    }
}

private struct AppearanceAlphaColorWell: NSViewRepresentable {
    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(frame: .zero)
        well.colorWellStyle = .default
        well.supportsAlpha = true
        well.color = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 0.35)
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {}

    static func dismantleNSView(_ well: NSColorWell, coordinator: ()) {
        well.deactivate()
    }
}

@MainActor
private func appearanceColorWells(in view: NSView?) -> [NSColorWell] {
    guard let view else { return [] }
    return (view as? NSColorWell).map { [$0] } ?? view.subviews.flatMap { appearanceColorWells(in: $0) }
}

@MainActor
private final class AppearanceTintPickerEventFixture {
    private static var hasFinishedLaunchingTestHost = false
    private let savedState = AppearanceTintPickerGlobalSnapshot()
    let value = AppearanceTintPickerTestValue()
    let panel: NSColorPanel
    let window: NSWindow
    private let host: NSHostingView<AppearanceTintPickerEventHost>
    private var eventNumber = 0

    var tintWell: LiquidGlassTintColorWell? {
        appearanceColorWells(in: host).compactMap { $0 as? LiquidGlassTintColorWell }.first
    }

    var contentWell: NSColorWell? {
        appearanceColorWells(in: host).first { !($0 is LiquidGlassTintColorWell) }
    }

    init() {
        panel = NSColorPanel.shared
        window = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 240, height: 100),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        host = NSHostingView(rootView: AppearanceTintPickerEventHost(value: value))
        window.isReleasedWhenClosed = false
        window.title = "Appearance 色井事件回归"
        window.contentView = host
        panel.isReleasedWhenClosed = false
        for well in savedState.activeWells { well.deactivate() }
        panel.orderOut(nil)
    }

    func prepare() throws {
        XCTAssertTrue(NSApp.setActivationPolicy(.regular))
        if !Self.hasFinishedLaunchingTestHost {
            Self.hasFinishedLaunchingTestHost = true
            NSApp.finishLaunching()
        }
        // target=nil：Cmd+W 必须沿真正 keyWindow 的响应链走原生 performClose，而不是直接 panel.close()。
        let menu = NSMenu(title: "AppearanceTests")
        let applicationItem = NSMenuItem(title: "AppearanceTests", action: nil, keyEquivalent: "")
        applicationItem.submenu = NSMenu(title: "AppearanceTests")
        menu.addItem(applicationItem)
        let fileItem = NSMenuItem(title: "文件", action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: "文件")
        let close = NSMenuItem(title: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        close.keyEquivalentModifierMask = [.command]
        fileMenu.addItem(close)
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)
        NSApp.mainMenu = menu
        try makeKey(window)
        host.layoutSubtreeIfNeeded()
        try waitUntil("可见 NSHostingView 应挂接真正的玻璃色井与允许 Alpha 的色井") {
            self.window.isVisible && self.tintWell?.window === self.window && self.contentWell?.window === self.window
                && (self.tintWell?.bounds.width ?? 0) > 4 && (self.tintWell?.bounds.height ?? 0) > 4
        }
    }

    func clickOuterFrame(of well: NSColorWell) throws {
        try makeKey(window)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(well.window === window)
        // SwiftUI 按 alignment rect 布局；旧系统色井 frame 的光学外扩区可能不参与宿主命中。
        // 点击对齐框左边缘内侧的原生外框，避开中间用于拖色的色块。
        let alignmentFrame = well.alignmentRect(forFrame: well.frame)
        let alignmentBounds = well.convert(alignmentFrame, from: well.superview)
        let point = NSPoint(x: alignmentBounds.minX + 2, y: alignmentBounds.midY)
        let location = well.convert(point, to: nil)
        let root = try XCTUnwrap(window.contentView)
        let hitPoint = root.superview?.convert(location, from: nil) ?? location
        let hit = try XCTUnwrap(root.hitTest(hitPoint), "事件坐标必须实际命中色井外框")
        guard hit === well || hit.isDescendant(of: well) else {
            XCTFail("鼠标命中了 \(type(of: hit))，而不是 \(type(of: well)) 的外框；frame=\(well.frame) bounds=\(well.bounds) alignment=\(alignmentBounds) point=\(point) location=\(location) hostFrame=\(root.frame) hostFlipped=\(root.isFlipped)")
            throw AppearanceTintPickerEventError.wrongHitTarget
        }
        eventNumber += 1
        let timestamp = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: location, modifierFlags: [], timestamp: timestamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1
        ))
        let up = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp, location: location, modifierFlags: [], timestamp: timestamp + 0.01,
            windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 0
        ))
        // super.mouseDown 会进入原生 tracking loop，必须先排入 mouseUp，不能等 sendEvent 返回后再发。
        NSApp.postEvent(up, atStart: true)
        NSApp.sendEvent(down)
        try waitUntil("原生鼠标跟踪后此色井必须 active 且共享颜色面板可见") {
            well.isActive && self.panel.isVisible
        }
        try waitForCallbacks()
    }

    func closePanelUsingCommandW() throws {
        try makeKey(panel)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w",
                isARepeat: false, keyCode: 13
            ))
            NSApp.sendEvent(event)
        }
        try waitUntil("真正 keyWindow 应通过菜单 / 响应链响应 Cmd+W 关闭颜色面板") { !self.panel.isVisible }
        XCTAssertTrue(window.isVisible, "Cmd+W 不得误关承载色井的窗口")
        try waitForCallbacks()
    }

    func removeTintPicker() {
        value.showsTintPicker = false
        host.layoutSubtreeIfNeeded()
    }

    func waitForCallbacks() throws {
        var reached = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { reached = true }
        try waitUntil("色井原生交互后的已排队回调应能完成") { reached }
    }

    func waitUntil(_ message: String, timeout: TimeInterval = 5,
                   file: StaticString = #filePath, line: UInt = #line,
                   _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail(message, file: file, line: line)
                throw AppearanceTintPickerEventError.timedOut
            }
            for _ in 0..<32 {
                guard Date() < deadline,
                      let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) else { break }
                NSApp.sendEvent(event)
            }
            RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.01)))
        }
    }

    private func makeKey(_ target: NSWindow) throws {
        // 命令行 XCTest 没有 App 主循环，先显示窗口才能让首次应用激活请求真正完成。
        target.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        try waitUntil("事件宿主应先真正激活") { NSApp.isActive }
        target.makeKeyAndOrderFront(nil)
        try waitUntil("事件必须发送给真正 keyWindow，而不是仅伪造 windowNumber") { NSApp.keyWindow === target }
    }

    func cleanup() {
        for well in appearanceColorWells(in: host) { well.deactivate() }
        window.contentView = nil
        window.orderOut(nil)
        window.close()
        savedState.restore()
    }
}

private enum AppearanceTintPickerEventError: Error {
    case timedOut, wrongHitTarget
}

/// 只借用共享面板，不接管 target/action/delegate；恢复原有活动色井、可见性、菜单与外观持久状态。
@MainActor
private struct AppearanceTintPickerGlobalSnapshot {
    private let environment = AppearanceEnvironmentSnapshot()
    private let menu = NSApplication.shared.mainMenu
    private let activationPolicy = NSApp.activationPolicy()
    private let keyWindow = NSApp.keyWindow
    private let mainWindow = NSApp.mainWindow
    private let showsAlpha = NSColorPanel.shared.showsAlpha
    private let color = NSColorPanel.shared.color
    private let mode = NSColorPanel.shared.mode
    private let continuous = NSColorPanel.shared.isContinuous
    private let frame = NSColorPanel.shared.frame
    private let wasVisible = NSColorPanel.shared.isVisible
    private let isReleasedWhenClosed = NSColorPanel.shared.isReleasedWhenClosed
    let activeWells: [NSColorWell] = NSApp.windows.flatMap { appearanceColorWells(in: $0.contentView) }.filter(\.isActive)

    func restore() {
        let panel = NSColorPanel.shared
        for well in activeWells where well.window != nil { well.activate(false) }
        panel.color = color
        panel.mode = mode
        panel.isContinuous = continuous
        panel.showsAlpha = showsAlpha
        panel.setFrame(frame, display: false)
        if wasVisible { panel.orderFront(nil) }
        else { panel.orderOut(nil) }
        panel.isReleasedWhenClosed = isReleasedWhenClosed
        environment.restore()
        NSApp.mainMenu = menu
        if let mainWindow, mainWindow.isVisible { mainWindow.makeMain() }
        if let keyWindow, keyWindow.isVisible { keyWindow.makeKey() }
        _ = NSApp.setActivationPolicy(activationPolicy)
    }
}

// MARK: - 外观测试隔离与独立数值参考

/// 必须在首次改 env/defaults 前创建；保留原对象类型与「不存在」状态。
private struct AppearanceDefaultsSnapshot {
    private let values: [(key: String, value: Any?)]

    init(keys: [String]) {
        values = keys.map { (key: $0, value: UserDefaults.standard.object(forKey: $0)) }
    }

    func restore() {
        for (key, value) in values {
            if let value { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }
}

@MainActor
private struct AppearanceEnvironmentSnapshot {
    private let defaults = AppearanceDefaultsSnapshot(keys: [
        AppAppearance.defaultsKey,
        AppAppearance.liquidGlassOpacityDefaultsKey,
        AppAppearance.liquidGlassTintDefaultsKey,
    ])
    private let appearance: AppAppearance
    private let opacity: Double
    private let tintHex: String?
    private let applicationAppearance: NSAppearance?

    init() {
        let env = AppEnvironment.shared
        appearance = env.appearance
        opacity = env.liquidGlassOpacity
        tintHex = env.liquidGlassTintHex
        applicationAppearance = NSApplication.shared.appearance
    }

    func restore() {
        let env = AppEnvironment.shared
        env.appearance = appearance
        env.liquidGlassOpacity = opacity
        env.liquidGlassTintHex = tintHex
        NSApplication.shared.appearance = applicationAppearance
        // didSet 会再次写键，因此原始持久状态必须最后恢复，不能污染原本缺省的配置。
        defaults.restore()
    }
}

@MainActor
private final class AppearanceChangeRecorder {
    var count = 0
}

private extension AppearanceTests {
    var appearanceTestNames: [NSAppearance.Name] {
        [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
    }

    func appearanceSRGB(_ color: NSColor, appearance: NSAppearance, file: StaticString = #filePath, line: UInt = #line) throws -> NSColor {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) }
        return try XCTUnwrap(resolved, "测试颜色必须可解析为 sRGB", file: file, line: line)
    }

    func appearanceComponents(_ color: NSColor) -> [Double] {
        [Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent)]
    }

    func appearanceLuminance(_ components: [Double]) -> Double {
        let linear = components.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
    }

    func appearanceContrast(background: NSColor, foreground: NSColor) -> Double {
        let backgroundComponents = appearanceComponents(background)
        let alpha = Double(foreground.alphaComponent)
        let compositedForeground = zip(backgroundComponents, appearanceComponents(foreground)).map { base, label in
            base * (1 - alpha) + label * alpha
        }
        let backgroundLuminance = appearanceLuminance(backgroundComponents)
        let foregroundLuminance = appearanceLuminance(compositedForeground)
        return (max(backgroundLuminance, foregroundLuminance) + 0.05) / (min(backgroundLuminance, foregroundLuminance) + 0.05)
    }

    func assertAppearanceColorsEqual(_ actual: NSColor, _ expected: NSColor, appearance: NSAppearance, file: StaticString = #filePath, line: UInt = #line) throws {
        let actual = try appearanceSRGB(actual, appearance: appearance, file: file, line: line)
        let expected = try appearanceSRGB(expected, appearance: appearance, file: file, line: line)
        for (actual, expected) in zip(appearanceComponents(actual), appearanceComponents(expected)) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6, file: file, line: line)
        }
        XCTAssertEqual(actual.alphaComponent, expected.alphaComponent, accuracy: 1e-6, file: file, line: line)
    }

    @MainActor
    func makeAppearanceWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "test.liquidGlass.\(UUID().uuidString)")
        toolbar.allowsUserCustomization = true
        window.toolbar = toolbar
        return window
    }

    @MainActor
    func assertAppearanceWindow(_ window: NSWindow, customizing: Bool = false, active: Bool? = nil, increaseContrast: Bool? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let env = AppEnvironment.shared
        let state = LiquidGlassEnvironmentState.shared
        let active = active ?? state.isActive(for: env.appearance)
        let increaseContrast = increaseContrast ?? state.increaseContrast
        let profile = LiquidGlassProfile(opacity: env.liquidGlassOpacity, increaseContrast: increaseContrast)
        XCTAssertEqual(window.titleVisibility, .hidden, file: file, line: line)
        XCTAssertEqual(window.styleMask.contains(.fullSizeContentView), active && !customizing, file: file, line: line)
        XCTAssertEqual(window.titlebarAppearsTransparent, active, file: file, line: line)
        XCTAssertEqual(window.isOpaque, active ? profile.opacity == 1 : true, file: file, line: line)
        let appearance = window.effectiveAppearance
        if active {
            XCTAssertEqual(window.titlebarSeparatorStyle, .none, file: file, line: line)
            XCTAssertEqual(window.backgroundColor.alphaComponent, CGFloat(profile.backgroundOpacity), accuracy: 1e-6, file: file, line: line)
            let expected = LiquidGlassPalette.backgroundColor(tintHex: env.liquidGlassTintHex, appearance: appearance, increaseContrast: increaseContrast)
                .withAlphaComponent(CGFloat(profile.backgroundOpacity))
            try assertAppearanceColorsEqual(window.backgroundColor, expected, appearance: appearance, file: file, line: line)
        } else {
            XCTAssertEqual(window.titlebarSeparatorStyle, .automatic, file: file, line: line)
            XCTAssertEqual(window.backgroundColor.alphaComponent, 1, accuracy: 1e-6, file: file, line: line)
            try assertAppearanceColorsEqual(window.backgroundColor, .windowBackgroundColor, appearance: appearance, file: file, line: line)
        }
    }
}
