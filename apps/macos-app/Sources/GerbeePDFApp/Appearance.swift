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
