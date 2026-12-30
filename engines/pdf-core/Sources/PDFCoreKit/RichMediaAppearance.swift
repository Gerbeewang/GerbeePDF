// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics
import AppKit
import CoreText
import ImageIO

/// 生成富媒体批注的 `/AP /N` 外观流。
///
/// 关键点：不依赖任何外部字体嵌入——按钮中文/英文文案用 CoreText 生成字形轮廓后转成 PDF 矢量填充路径，
/// 因此在 Acrobat / 福昕 / PDF.js / Poppler / PDFKit 中没有字体替换或中文方框风险。
public enum RichMediaAppearanceBuilder {

    public struct GeneratedAppearance {
        public var streamData: Data       // PDF 内容流字节（未压缩）
        public var resourcesDict: [String: PDFValue]
    }

    public static func hexToRGB(_ hex: String) -> (CGFloat, CGFloat, CGFloat) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return (0.145, 0.388, 0.922) } // #2563EB
        return (CGFloat((v >> 16) & 0xFF) / 255.0, CGFloat((v >> 8) & 0xFF) / 255.0, CGFloat(v & 0xFF) / 255.0)
    }

    /// 按钮外观流：圆角填充 + 内描边 + 矢量文字居中。
    public static func button(caption: String, width: CGFloat, height: CGFloat, fillHex: String) -> GeneratedAppearance {
        let w = max(16, width), h = max(12, height)
        let (r, g, b) = hexToRGB(fillHex)
        var cmd = ""
        cmd += "\(fmt(r)) \(fmt(g)) \(fmt(b)) rg\n"
        cmd += roundedRectPath(x: 0, y: 0, w: w, h: h, radius: min(8, h * 0.22)) + " f\n"
        // 顶部浅色高光条（预混浅白色替代透明度操作符，兼容所有阅读器）
        let hr = r * 0.86 + 0.14, hg = g * 0.86 + 0.14, hb = b * 0.86 + 0.14
        cmd += "\(fmt(hr)) \(fmt(hg)) \(fmt(hb)) rg\n"
        cmd += roundedRectPath(x: 1, y: h * 0.55, w: max(1, w - 2), h: max(1, h * 0.45 - 1), radius: min(6, h * 0.18)) + " f\n"
        let sr = r * 0.65, sg = g * 0.65, sb = b * 0.65
        cmd += "\(fmt(sr)) \(fmt(sg)) \(fmt(sb)) RG 0.6 w\n"
        cmd += roundedRectPath(x: 0.3, y: 0.3, w: max(1, w - 0.6), h: max(1, h - 0.6), radius: min(8, h * 0.22)) + " S\n"
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            var fontSize = min(h * 0.42, 18)
            if fontSize < 7 { fontSize = 7 }
            let glyphPaths = makeGlyphPaths(for: trimmed, fontSize: fontSize, fitWidth: w * 0.86)
            cmd += "1 1 1 rg\n" + glyphPaths(w / 2, h / 2)
        }
        return GeneratedAppearance(
            streamData: Data(cmd.utf8),
            resourcesDict: ["ProcSet": .array([.name("PDF")])]
        )
    }

    /// 完整的视频海报（返回 PDF 流列表：第一个是 Form XObject 主外观流，后续是引用的图片流）
    /// 布局：封面图铺满 + 顶部深色标题条（左对齐标题）+ 居中蓝色播放圆钮。
    public static func buildVideoAppearance(posterJPEG: Data?, width: CGFloat, height: CGFloat, label: String) -> (form: GeneratedAppearance, extraStreams: [(name: String, value: PDFValue)]) {
        let w = max(32, width), h = max(32, height)
        if let jpeg = posterJPEG, let cgImg = decodeJPEGToRGB(jpeg) {
            let imgW = cgImg.width, imgH = cgImg.height
            let coverScale = max(w / CGFloat(imgW), h / CGFloat(imgH))
            let drawW = CGFloat(imgW) * coverScale, drawH = CGFloat(imgH) * coverScale
            let ox = (w - drawW) / 2, oy = (h - drawH) / 2
            let radius = min(10, min(w, h) * 0.06)
            let barH = min(34, max(20, h * 0.14))
            let barY = h - barH
            var cmd = ""
            cmd += roundedRectPath(x: 0, y: 0, w: w, h: h, radius: radius) + " W n\n"
            cmd += "q \(fmt(drawW)) 0 0 \(fmt(drawH)) \(fmt(ox)) \(fmt(oy)) cm /Im0 Do Q\n"
            // 顶部标题条（PDF Y 向上，顶部位于 [h - barH, h]）
            cmd += "0.06 0.09 0.16 rg 0 \(fmt(barY)) \(fmt(w)) \(fmt(barH)) re f\n"
            let labelText = label.isEmpty ? "视频" : label
            let padX = min(12, max(6, w * 0.04))
            let fontSize = min(12.5, max(8, barH * 0.46))
            cmd += "1 1 1 rg\n" + makeLeftAlignedGlyphPaths(for: labelText, fontSize: fontSize, fitWidth: max(10, w - padX * 2))(padX, barY + barH / 2)
            let btnDiameter = min(56, max(28, min(w, h - barH) * 0.30))
            let btnRadius = btnDiameter / 2
            cmd += playTriangle(
                in: CGRect(x: w / 2 - btnRadius, y: (h - barH) / 2 - btnRadius, width: btnDiameter, height: btnDiameter),
                backgroundRadius: btnRadius
            )
            cmd += "0.85 0.88 0.93 RG 0.8 w\n" + roundedRectPath(x: 0.4, y: 0.4, w: w - 0.8, h: h - 0.8, radius: radius) + " S\n"

            var res: [String: PDFValue] = ["ProcSet": .array([.name("PDF"), .name("ImageC")])]
            // Im0 由调用方分配间接对象号后填入
            res["XObject"] = .dictionary(["Im0": .placeholder])
            let form = GeneratedAppearance(streamData: Data(cmd.utf8), resourcesDict: res)
            let imgStream = rawImageStream(cgImage: cgImg, width: imgW, height: imgH)
            return (form, [("Im0", imgStream)])
        }
        let placeholder = videoPlaceholder(width: w, height: h, label: label, posterJPEG: nil)
        return (placeholder, [])
    }

    public static func soundAppearance(width: CGFloat, height: CGFloat, label: String) -> GeneratedAppearance {
        let w = max(24, width), h = max(24, height)
        var cmd = ""
        let radius = min(12, min(w, h) * 0.2)
        // 柔和蓝紫渐变替代色块背景
        cmd += "0.95 0.96 1 rg\n" + roundedRectPath(x: 0, y: 0, w: w, h: h, radius: radius) + " f\n"
        cmd += "0.55 0.62 0.98 RG 1 w\n" + roundedRectPath(x: 0.5, y: 0.5, w: w - 1, h: h - 1, radius: radius) + " S\n"
        // 喇叭图标 + 声波弧
        let cx = w * 0.32, cy = h * 0.5, s = min(w, h) * 0.28
        cmd += "0.29 0.35 0.78 rg\n"
        cmd += "\(fmt(cx - s)) \(fmt(cy - s * 0.4)) m \(fmt(cx - s * 0.5)) \(fmt(cy - s * 0.4)) l \(fmt(cx + s * 0.1)) \(fmt(cy - s)) l \(fmt(cx + s * 0.1)) \(fmt(cy + s)) l \(fmt(cx - s * 0.5)) \(fmt(cy + s * 0.4)) l \(fmt(cx - s)) \(fmt(cy + s * 0.4)) l h f\n"
        cmd += "0.4 0.45 0.9 RG 2 w\n"
        cmd += waveArc(cx: cx + s * 0.35, cy: cy, r: s * 0.75, startDeg: -45, endDeg: 45)
        cmd += waveArc(cx: cx + s * 0.35, cy: cy, r: s * 1.2, startDeg: -50, endDeg: 50)
        // 文字标签
        let text = label.isEmpty ? "音频" : label
        cmd += "0.2 0.24 0.5 rg\n" + makeGlyphPaths(for: text, fontSize: min(14, max(8, h * 0.22)), fitWidth: w * 0.45)(w * 0.75, h / 2)
        return GeneratedAppearance(streamData: Data(cmd.utf8), resourcesDict: ["ProcSet": .array([.name("PDF")])])
    }

    public static func threeDAppearance(width: CGFloat, height: CGFloat, label: String) -> GeneratedAppearance {
        let w = max(32, width), h = max(32, height)
        let r = min(10, min(w, h) * 0.05)
        var cmd = "0.95 0.98 0.96 rg\n" + roundedRectPath(x: 0, y: 0, w: w, h: h, radius: r) + " f\n"
        cmd += "0.2 0.75 0.45 RG 1 w\n" + roundedRectPath(x: 0.5, y: 0.5, w: w - 1, h: h - 1, radius: r) + " S\n"
        // 画一个线框立方体代表 3D 模型
        let s = min(w * 0.45, h * 0.42)
        let cx = w * 0.5, cy = h * 0.58
        let iso = s * 0.5, rise = s * 0.28
        let p0 = CGPoint(x: cx - s * 0.5, y: cy - s * 0.35)
        let p1 = CGPoint(x: cx + s * 0.5, y: cy - s * 0.35)
        let p2 = CGPoint(x: cx + s * 0.5 + iso * 0.6, y: cy - s * 0.35 + rise)
        let p3 = CGPoint(x: cx - s * 0.5 + iso * 0.6, y: cy - s * 0.35 + rise)
        let lift = s * 0.8
        let top = [p0, p1, p2, p3].map { CGPoint(x: $0.x, y: $0.y + lift) }
        _ = iso
        cmd += "0.25 0.62 0.38 rg\n"
        cmd += polyPath([p0, p1, CGPoint(x: p1.x, y: p1.y + lift), CGPoint(x: p0.x, y: p0.y + lift)]) + " f\n"
        cmd += "0.32 0.74 0.48 rg\n" + polyPath([p1, p2, top[2], top[1]]) + " f\n"
        cmd += "0.68 0.9 0.76 rg\n" + polyPath(top) + " f\n"
        cmd += "0.15 0.45 0.26 RG 1.2 w\n"
        cmd += polyPath([p0, p1, top[1], top[0]]) + " S\n"
        cmd += polyPath([p1, p2, top[2], top[1]]) + " S\n"
        cmd += polyPath(top) + " S\n"

        let text = label.isEmpty ? "3D" : label
        cmd += "0.12 0.38 0.22 rg\n" + makeGlyphPaths(for: text, fontSize: min(13, max(8, h * 0.085)), fitWidth: w * 0.86)(w / 2, max(8, h * 0.11))
        return GeneratedAppearance(streamData: Data(cmd.utf8), resourcesDict: ["ProcSet": .array([.name("PDF")])])
    }

    // MARK: - 私有绘图辅助

    private static func fmt(_ v: CGFloat) -> String {
        var s = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(v))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : s
    }

    private static func roundedRectPath(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, radius r: CGFloat) -> String {
        let rad = max(0, min(r, min(w, h) / 2))
        if rad < 0.5 {
            return "\(fmt(x)) \(fmt(y)) \(fmt(w)) \(fmt(h)) re"
        }
        let k: CGFloat = 0.55228475
        let x2 = x + w, y2 = y + h
        return """
        \(fmt(x + rad)) \(fmt(y)) m
        \(fmt(x2 - rad)) \(fmt(y)) l
        \(fmt(x2 - rad + rad * k)) \(fmt(y)) \(fmt(x2)) \(fmt(y + rad - rad * k)) \(fmt(x2)) \(fmt(y + rad)) c
        \(fmt(x2)) \(fmt(y2 - rad)) l
        \(fmt(x2)) \(fmt(y2 - rad + rad * k)) \(fmt(x2 - rad + rad * k)) \(fmt(y2)) \(fmt(x2 - rad)) \(fmt(y2)) c
        \(fmt(x + rad)) \(fmt(y2)) l
        \(fmt(x + rad - rad * k)) \(fmt(y2)) \(fmt(x)) \(fmt(y2 - rad + rad * k)) \(fmt(x)) \(fmt(y2 - rad)) c
        \(fmt(x)) \(fmt(y + rad)) l
        \(fmt(x)) \(fmt(y + rad - rad * k)) \(fmt(x + rad - rad * k)) \(fmt(y)) \(fmt(x + rad)) \(fmt(y)) c h
        """
    }

    private static func polyPath(_ pts: [CGPoint]) -> String {
        guard let first = pts.first else { return "" }
        var s = "\(fmt(first.x)) \(fmt(first.y)) m "
        for p in pts.dropFirst() { s += "\(fmt(p.x)) \(fmt(p.y)) l " }
        return s + "h"
    }

    private static func waveArc(cx: CGFloat, cy: CGFloat, r: CGFloat, startDeg: CGFloat, endDeg: CGFloat) -> String {
        // 用折线近似小弧度，简单可靠
        var s = ""
        let steps = 14
        for i in 0...steps {
            let a = (startDeg + (endDeg - startDeg) * CGFloat(i) / CGFloat(steps)) * .pi / 180
            let x = cx + cos(a) * r, y = cy + sin(a) * r
            s += (i == 0 ? "\(fmt(x)) \(fmt(y)) m\n" : "\(fmt(x)) \(fmt(y)) l\n")
        }
        return s + "S\n"
    }

    private static func playTriangle(in rect: CGRect, backgroundRadius: CGFloat) -> String {
        let cx = rect.midX - rect.width * 0.2, cy = rect.midY
        let r = backgroundRadius
        let bcx = cx + rect.width * 0.2
        var out = "0.15 0.39 0.92 rg\n" + circleApprox(cx: bcx, cy: cy, r: r) + " f\n"
        out += "1 1 1 rg\n"
        let triCx = bcx + r * 0.06
        out += polyPath([
            CGPoint(x: triCx - r * 0.32, y: cy - r * 0.42),
            CGPoint(x: triCx - r * 0.32, y: cy + r * 0.42),
            CGPoint(x: triCx + r * 0.5, y: cy)
        ]) + " f\n"
        return out
    }

    private static func circleApprox(cx: CGFloat, cy: CGFloat, r: CGFloat) -> String {
        let k: CGFloat = 0.55228475 * r
        return """
        \(fmt(cx + r)) \(fmt(cy)) m
        \(fmt(cx + r)) \(fmt(cy + k)) \(fmt(cx + k)) \(fmt(cy + r)) \(fmt(cx)) \(fmt(cy + r)) c
        \(fmt(cx - k)) \(fmt(cy + r)) \(fmt(cx - r)) \(fmt(cy + k)) \(fmt(cx - r)) \(fmt(cy)) c
        \(fmt(cx - r)) \(fmt(cy - k)) \(fmt(cx - k)) \(fmt(cy - r)) \(fmt(cx)) \(fmt(cy - r)) c
        \(fmt(cx + k)) \(fmt(cy - r)) \(fmt(cx + r)) \(fmt(cy - k)) \(fmt(cx + r)) \(fmt(cy)) c h
        """
    }

    private static func videoPlaceholder(width w: CGFloat, height h: CGFloat, label: String, posterJPEG: Data?) -> GeneratedAppearance {
        let radius = min(10, min(w, h) * 0.06)
        let barH = min(34, max(20, h * 0.14))
        let barY = h - barH
        var cmd = roundedRectPath(x: 0, y: 0, w: w, h: h, radius: radius) + " W n\n"
        cmd += "0.10 0.14 0.24 rg 0 0 \(fmt(w)) \(fmt(h)) re f\n"
        cmd += "0.06 0.09 0.16 rg 0 \(fmt(barY)) \(fmt(w)) \(fmt(barH)) re f\n"
        let text = label.isEmpty ? "视频" : label
        let padX = min(12, max(6, w * 0.04))
        let fontSize = min(12.5, max(8, barH * 0.46))
        cmd += "0.95 0.97 1 rg\n" + makeLeftAlignedGlyphPaths(for: text, fontSize: fontSize, fitWidth: max(10, w - padX * 2))(padX, barY + barH / 2)
        let btnDiameter = min(56, max(28, min(w, h - barH) * 0.30))
        let btnRadius = btnDiameter / 2
        cmd += playTriangle(
            in: CGRect(x: w / 2 - btnRadius, y: (h - barH) / 2 - btnRadius, width: btnDiameter, height: btnDiameter),
            backgroundRadius: btnRadius
        )
        cmd += "0.55 0.68 0.95 RG 1 w\n" + roundedRectPath(x: 0.5, y: 0.5, w: w - 1, h: h - 1, radius: radius) + " S\n"
        return GeneratedAppearance(streamData: Data(cmd.utf8), resourcesDict: ["ProcSet": .array([.name("PDF")])])
    }

    /// 将已解码的封面位图重编码为标准 RGB baseline JPEG，以 DCTDecode 直接嵌入（兼容所有阅读器，不依赖复杂色彩空间）。
    private static func rawImageStream(cgImage cgImg: CGImage, width: Int, height: Int) -> PDFValue {
        let outData = NSMutableData()
        if let dest = CGImageDestinationCreateWithData(outData, "public.jpeg" as CFString, 1, nil) {
            let opts = [kCGImageDestinationLossyCompressionQuality as String: 0.88] as CFDictionary
            CGImageDestinationAddImage(dest, cgImg, opts)
            if CGImageDestinationFinalize(dest), outData.length > 0 {
                return .stream(dict: [
                    "Type": .name("XObject"),
                    "Subtype": .name("Image"),
                    "Width": .integer(cgImg.width),
                    "Height": .integer(cgImg.height),
                    "ColorSpace": .name("DeviceRGB"),
                    "BitsPerComponent": .integer(8),
                    "Filter": .name("DCTDecode")
                ], data: outData as Data, compressed: false)
            }
        }
        return .stream(dict: ["Type": .name("XObject"), "Subtype": .name("Image"), "Width": .integer(max(1, width)), "Height": .integer(max(1, height)), "ColorSpace": .name("DeviceRGB"), "BitsPerComponent": .integer(8)], data: Data(count: max(1, width) * max(1, height) * 3), compressed: false)
    }

    private static func decodeJPEGToRGB(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 用 CoreText 把字符串转为可平移缩放的 PDF 填充路径生成闭包，支持中文、英文和常用符号。
    private static func buildGlyphPathData(for text: String, fontSize: CGFloat, fitWidth: CGFloat) -> (pathString: String, bounds: CGRect, scale: CGFloat) {
        let font = NSFont.boldSystemFont(ofSize: fontSize)
        let attr = NSAttributedString(string: text, attributes: [
            .font: font,
            NSAttributedString.Key("NSColor"): NSColor.white
        ])
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        let maxW = max(1, fitWidth)
        let scale = bounds.width > maxW && bounds.width > 0 ? maxW / bounds.width : 1.0

        let runs = CTLineGetGlyphRuns(line) as NSArray
        var pathString = ""
        for runObj in runs {
            let run = runObj as! CTRun
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            let attrsDict = CTRunGetAttributes(run) as! [CFString: Any]
            let runFont: CTFont = (attrsDict[kCTFontAttributeName] as! CTFont)
            for i in 0..<count {
                guard let cgPath = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) else { continue }
                let originX = positions[i].x * scale
                let originY = positions[i].y * scale
                pathString += transformPath(cgPath, scaleX: scale, scaleY: scale, offsetX: originX, offsetY: originY)
            }
        }
        return (pathString, bounds, scale)
    }

    private static func makeGlyphPaths(for text: String, fontSize: CGFloat, fitWidth: CGFloat) -> (CGFloat, CGFloat) -> String {
        let (pathString, bounds, scale) = buildGlyphPathData(for: text, fontSize: fontSize, fitWidth: fitWidth)
        return { centerX, centerY in
            guard !pathString.isEmpty else { return "" }
            let tx = centerX - (bounds.midX * scale)
            let ty = centerY - (bounds.minY * scale + bounds.height * scale * 0.5)
            return "q 1 0 0 1 \(fmt(tx)) \(fmt(ty)) cm\n\(pathString) Q\n"
        }
    }

    private static func makeLeftAlignedGlyphPaths(for text: String, fontSize: CGFloat, fitWidth: CGFloat) -> (CGFloat, CGFloat) -> String {
        let (pathString, bounds, scale) = buildGlyphPathData(for: text, fontSize: fontSize, fitWidth: fitWidth)
        return { leftX, centerY in
            guard !pathString.isEmpty else { return "" }
            let tx = leftX - (bounds.minX * scale)
            let ty = centerY - (bounds.minY * scale + bounds.height * scale * 0.5)
            return "q 1 0 0 1 \(fmt(tx)) \(fmt(ty)) cm\n\(pathString) Q\n"
        }
    }

    private static func transformPath(_ path: CGPath, scaleX: CGFloat, scaleY: CGFloat, offsetX: CGFloat, offsetY: CGFloat) -> String {
        var out = ""
        var currentPoint = CGPoint.zero
        var subpathStart = CGPoint.zero
        path.applyWithBlock { ptr in
            let el = ptr.pointee
            func mapped(_ p: CGPoint) -> CGPoint {
                CGPoint(x: p.x * scaleX + offsetX, y: p.y * scaleY + offsetY)
            }
            func pt(_ p: CGPoint) -> String {
                "\(fmt(p.x)) \(fmt(p.y))"
            }
            switch el.type {
            case .moveToPoint:
                let p = mapped(el.points[0])
                out += pt(p) + " m\n"
                currentPoint = p
                subpathStart = p
            case .addLineToPoint:
                let p = mapped(el.points[0])
                out += pt(p) + " l\n"
                currentPoint = p
            case .addQuadCurveToPoint:
                // 将 TrueType 二次贝塞尔曲线 (P0, Q, P2) 精确升阶为 PDF 三次贝塞尔曲线 (P0, C1, C2, P2)
                let p0 = currentPoint
                let q = mapped(el.points[0])
                let p2 = mapped(el.points[1])
                let c1 = CGPoint(x: p0.x + (2.0 / 3.0) * (q.x - p0.x), y: p0.y + (2.0 / 3.0) * (q.y - p0.y))
                let c2 = CGPoint(x: p2.x + (2.0 / 3.0) * (q.x - p2.x), y: p2.y + (2.0 / 3.0) * (q.y - p2.y))
                out += "\(pt(c1)) \(pt(c2)) \(pt(p2)) c\n"
                currentPoint = p2
            case .addCurveToPoint:
                let p1 = mapped(el.points[0])
                let p2 = mapped(el.points[1])
                let p3 = mapped(el.points[2])
                out += "\(pt(p1)) \(pt(p2)) \(pt(p3)) c\n"
                currentPoint = p3
            case .closeSubpath:
                if !out.hasSuffix("h\n") && !out.isEmpty {
                    out += "h\n"
                }
                currentPoint = subpathStart
            @unknown default:
                break
            }
        }
        if !out.isEmpty { out += "f\n" }
        return out
    }
}
