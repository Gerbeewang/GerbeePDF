// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import CoreImage
import PDFCoreKit

/// PDF 显示层非破坏性滤镜：只影响屏幕显示，不影响文档内容、打印、导出、缩略图。
extension GerbeePDFView {
    func applyDisplayMode(_ mode: GerbeePDFDisplayMode) {
        // PDFView 层：通过 CALayer filters 实现显示层滤镜（非破坏性）。
        let filters: [Any]
        switch mode {
        case .original:
            filters = []
        case .inverted:
            filters = [CIFilter(name: "CIColorInvert") as Any]
        case .grayscale:
            filters = [CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0]) as Any]
        case .paperGray:
            if let f = CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0.2, kCIInputBrightnessKey: 0.15]) {
                filters = [f]
            } else { filters = [] }
        }
        wantsLayer = true
        layer?.filters = mode == .original ? [] : filters
        layer?.setNeedsDisplay()
        // 同时用于 subviews 图层树（PDFView 内部由多个 layer 组成时）
        if let sublayers = layer?.sublayers {
            for l in sublayers where l !== layer {
                l.filters = mode == .original ? nil : filters
            }
        }
    }
}
