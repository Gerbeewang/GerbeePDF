// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import CoreImage
import PDFCoreKit

/// PDF 显示层非破坏性滤镜：只影响屏幕显示，不影响文档内容、打印、导出、缩略图。
extension GerbeePDFView {
    /// 收集作用于当前显示模式的 CoreImage 滤镜（使用 compactMap 避免 nil 混入 filters 数组）。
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

    /// 定位真正承载页面内容的图层：PDFView 内部为 NSScrollView → documentView（PDFKit 内部视图），
    /// 滤镜必须作用到 documentView 及其图层链，且需开启 `layerUsesCoreImageFilters`。
    private var contentHostView: NSView {
        if let scroll = subviews.compactMap({ $0 as? NSScrollView }).first {
            if let docView = scroll.documentView { return docView }
            return scroll
        }
        return self
    }

    func applyDisplayMode(_ mode: GerbeePDFDisplayMode) {
        let ciFilters = displayFilters(for: mode)
        let baseFilters: [Any] = mode == .original ? [] : ciFilters
        // 应用范围：PDFView 自身 + 内容宿主视图（documentView）+ 其祖先/直接子层
        let targets: [NSView] = [self, contentHostView]
        for view in targets {
            view.wantsLayer = true
            view.layerUsesCoreImageFilters = true
            view.layer?.filters = mode == .original ? nil : baseFilters
            view.layer?.setNeedsDisplay()
            if let sublayers = view.layer?.sublayers {
                for l in sublayers where l !== view.layer {
                    l.filters = mode == .original ? nil : baseFilters
                }
            }
            view.needsDisplay = true
        }
        // 若 documentView 还有内部子视图（PDFKit 的页面容器层），一并穿透
        for sub in contentHostView.subviews {
            sub.wantsLayer = true
            sub.layerUsesCoreImageFilters = true
            sub.layer?.filters = mode == .original ? nil : baseFilters
            sub.needsDisplay = true
        }
        // 触发重绘，使滤镜立即生效（缩放/滚动时 CoreImage filters 随图层合成）
        needsDisplay = true
    }
}
