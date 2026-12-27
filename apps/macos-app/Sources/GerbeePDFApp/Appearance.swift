// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import CoreImage
import PDFCoreKit

/// PDF 显示层非破坏性滤镜：只影响屏幕显示，不影响文档内容、打印、导出、缩略图。
/// 采用 PDFView 的 `compositingFilter`（layer / documentView）叠加 CoreImage 滤镜（CIColorInvert / CIColorControls），
/// 不修改文档对象，任何缩放/滚动即时生效。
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

    func applyDisplayMode(_ mode: GerbeePDFDisplayMode) {
        let ciFilters = displayFilters(for: mode)
        let filters: [Any] = mode == .original ? [] : ciFilters
        // 1) PDFView 自身层（通常页面内容位于其 layer 或 scrollView.documentView 中）
        wantsLayer = true
        layerUsesCoreImageFilters = true
        layer?.filters = mode == .original ? nil : filters
        // 2) 穿透 NSScrollView.documentView 及其子视图（PDFKit 渲染层）
        let scroll = subviews.compactMap { $0 as? NSScrollView }.first
        let contentView: NSView? = scroll?.documentView ?? scroll
        var targets: [NSView] = [self]
        if let contentView { targets.append(contentView) }
        if let scroll { targets.append(scroll) }
        if let contentView { targets.append(contentsOf: contentView.subviews) }
        for v in targets {
            v.wantsLayer = true
            v.layerUsesCoreImageFilters = true
            v.layer?.filters = mode == .original ? nil : filters
            if let sublayers = v.layer?.sublayers {
                for l in sublayers where l !== v.layer {
                    l.filters = mode == .original ? nil : filters
                }
            }
            v.needsDisplay = true
        }
        // compositingFilter 兼容层（某些 macOS 版本 filters 数组不生效）
        if mode == .original {
            layer?.compositingFilter = nil
            contentView?.layer?.compositingFilter = nil
        } else if mode == .inverted {
            layer?.compositingFilter = "colorInvert"
            contentView?.layer?.compositingFilter = "colorInvert"
        } else {
            layer?.compositingFilter = nil
            contentView?.layer?.compositingFilter = nil
        }
        needsDisplay = true
    }
}
