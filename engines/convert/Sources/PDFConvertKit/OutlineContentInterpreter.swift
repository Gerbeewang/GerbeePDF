// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics
import CoreText
import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - 状态与回调

/// CGPDFScanner 静态回调需要不捕获上下文的 C 函数：通过本文件内全局 static 函数 + 传入 info 指针实现。
final class OutlineInterpreterState {
    var ctx: CGContext
    init(ctx: CGContext) { self.ctx = ctx }
    var ctmStack: [CGAffineTransform] = []
    var ctm: CGAffineTransform = .identity
    var fillColor: CGColor = CGColor(gray: 0, alpha: 1)
    var strokeColor: CGColor = CGColor(gray: 0, alpha: 1)
    var lineWidth: CGFloat = 1
    var lineCap: CGLineCap = .butt
    var lineJoin: CGLineJoin = .miter
    var miterLimit: CGFloat = 10
    var dashPhase: CGFloat = 0
    var dashLengths: [CGFloat] = []
    var path = CGMutablePath()
    var currentPoint: CGPoint = .zero
    var fillRuleEvenOdd = false
    var clipPending = false
    var clipRuleEvenOdd = false
    // text state
    var textMatrix = CGAffineTransform.identity
    var lineMatrix = CGAffineTransform.identity
    var textLeading: CGFloat = 0
    var charSpacing: CGFloat = 0
    var wordSpacing: CGFloat = 0
    var horizScale: CGFloat = 1
    var rise: CGFloat = 0
    var renderMode: Int = 0
    var fontKey = ""
    var fontSize: CGFloat = 12
    var fonts: [String: PageFontInfo] = [:]
    var pageToDisplay = CGAffineTransform.identity
    var resources: CGPDFDictionaryRef?
    var hadText = false
    var hadUnsupported = false
    var visitedForms = Set<UInt>()
    var depth = 0
    var colorSpaceStack: [CGColorSpace] = []
    var colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB()
    var textClip = false
    var inText = false
    var maxDepth = 8
    var lastDrawnGlyphPaths = 0
    /// true: 文本操作符只标记 hadText，不实际绘制（由外部用 PDFKit 精确行位置绘制轮廓）
    var skipTextGlyphs = false
    /// skipTextGlyphs 时记录由系统未安装字体绘制的文本及其页面空间包围框（供 --missing-font box 精确匹配行）
    var missingFontRegions: [MissingFontRegion] = []
}

/// 内容流扫描阶段捕获的缺失字体文本区域（页面坐标）。
struct MissingFontRegion {
    var text: String
    var bounds: CGRect
}

struct PageFontInfo {
    var baseFont: String
    var isType0: Bool
    var isType3: Bool
    var isStandard14: Bool
}

enum OutlineInterpreter {
    typealias S = OutlineInterpreterState

    static func state(_ info: UnsafeMutableRawPointer?) -> S? {
        guard let info else { return nil }
        return Unmanaged<S>.fromOpaque(info).takeUnretainedValue()
    }

    static func popMatrix(_ scanner: CGPDFScannerRef) -> CGAffineTransform? {
        var a: CGPDFReal = 0, b: CGPDFReal = 0, c: CGPDFReal = 0, d: CGPDFReal = 0, e: CGPDFReal = 0, f: CGPDFReal = 0
        guard CGPDFScannerPopNumber(scanner, &f),
              CGPDFScannerPopNumber(scanner, &e),
              CGPDFScannerPopNumber(scanner, &d),
              CGPDFScannerPopNumber(scanner, &c),
              CGPDFScannerPopNumber(scanner, &b),
              CGPDFScannerPopNumber(scanner, &a) else { return nil }
        return CGAffineTransform(a: CGFloat(a), b: CGFloat(b), c: CGFloat(c), d: CGFloat(d),
                                 tx: CGFloat(e), ty: CGFloat(f))
    }

    static func popNumbers(_ scanner: CGPDFScannerRef, _ n: Int) -> [CGFloat]? {
        var vals = [CGFloat](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var v: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &v) else { return nil }
            vals[i] = CGFloat(v)
        }
        return vals
    }

    static func makeTable() -> CGPDFOperatorTableRef {
        let table = CGPDFOperatorTableCreate()!
        // 图形状态
        OutlineInterpreter.set(table, "q") { scanner, info in
            _ = scanner
            guard let st = OutlineInterpreter.state(info) else { return }
            st.ctmStack.append(st.ctm)
            st.colorSpaceStack.append(st.colorSpace)
            st.ctx.saveGState()
        }
        OutlineInterpreter.set(table, "Q") { scanner, info in
            _ = scanner
            guard let st = OutlineInterpreter.state(info) else { return }
            if let last = st.ctmStack.popLast() { st.ctm = last }
            if let cs = st.colorSpaceStack.popLast() { st.colorSpace = cs }
            st.ctx.restoreGState()
        }
        OutlineInterpreter.set(table, "cm") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let m = OutlineInterpreter.popMatrix(scanner) else { return }
            st.ctm = m.concatenating(st.ctm)
        }
        OutlineInterpreter.set(table, "w") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.lineWidth = max(0.01, v[0]); st.ctx.setLineWidth(st.lineWidth)
        }
        OutlineInterpreter.set(table, "J") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var v: CGPDFInteger = 0
            if CGPDFScannerPopInteger(scanner, &v) { st.lineCap = CGLineCap(rawValue: Int32(v)) ?? .butt; st.ctx.setLineCap(st.lineCap) }
        }
        OutlineInterpreter.set(table, "j") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var v: CGPDFInteger = 0
            if CGPDFScannerPopInteger(scanner, &v) { st.lineJoin = CGLineJoin(rawValue: Int32(v)) ?? .miter; st.ctx.setLineJoin(st.lineJoin) }
        }
        OutlineInterpreter.set(table, "M") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.miterLimit = v[0]; st.ctx.setMiterLimit(st.miterLimit)
        }
        OutlineInterpreter.set(table, "d") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var phase: CGPDFReal = 0
            var arr: CGPDFArrayRef?
            // 栈顺序：先 pop phase，再 pop array
            guard CGPDFScannerPopNumber(scanner, &phase), CGPDFScannerPopArray(scanner, &arr), let arr else { return }
            var lengths: [CGFloat] = []
            for i in 0..<CGPDFArrayGetCount(arr) {
                var n: CGPDFReal = 0
                if CGPDFArrayGetNumber(arr, i, &n) { lengths.append(CGFloat(n)) }
            }
            st.dashPhase = CGFloat(phase); st.dashLengths = lengths
            st.ctx.setLineDash(phase: st.dashPhase, lengths: lengths)
        }
        OutlineInterpreter.set(table, "gs") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var namePtr: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &namePtr), let np = namePtr {
                // 解析 ExtGState 中的 LW / CA / ca / BM 等常用项（简化：忽略不认识的）
                OutlineInterpreter.applyExtGState(st, name: String(cString: np))
            }
        }

        // 路径
        OutlineInterpreter.set(table, "m") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 2) else { return }
            let pt = CGPoint(x: v[0], y: v[1])
            st.path.move(to: pt); st.currentPoint = pt
        }
        OutlineInterpreter.set(table, "l") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 2) else { return }
            let pt = CGPoint(x: v[0], y: v[1])
            st.path.addLine(to: pt); st.currentPoint = pt
        }
        OutlineInterpreter.set(table, "c") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 6) else { return }
            let p1 = CGPoint(x: v[0], y: v[1]), p2 = CGPoint(x: v[2], y: v[3]), p3 = CGPoint(x: v[4], y: v[5])
            st.path.addCurve(to: p3, control1: p1, control2: p2); st.currentPoint = p3
        }
        OutlineInterpreter.set(table, "v") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 4) else { return }
            let p2 = CGPoint(x: v[0], y: v[1]), p3 = CGPoint(x: v[2], y: v[3])
            st.path.addCurve(to: p3, control1: st.currentPoint, control2: p2); st.currentPoint = p3
        }
        OutlineInterpreter.set(table, "y") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 4) else { return }
            let p1 = CGPoint(x: v[0], y: v[1]), p3 = CGPoint(x: v[2], y: v[3])
            st.path.addCurve(to: p3, control1: p1, control2: p3); st.currentPoint = p3
        }
        OutlineInterpreter.set(table, "h") { _, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            st.path.closeSubpath()
        }
        OutlineInterpreter.set(table, "re") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 4) else { return }
            st.path.addRect(CGRect(x: v[0], y: v[1], width: v[2], height: v[3]))
            st.currentPoint = CGPoint(x: v[0], y: v[1])
        }
        // 绘制路径
        OutlineInterpreter.set(table, "f") { _, info in OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: true, stroke: false) }
        OutlineInterpreter.set(table, "F") { _, info in OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: true, stroke: false) }
        OutlineInterpreter.set(table, "f*") { _, info in OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: true, stroke: false, evenOdd: true) }
        OutlineInterpreter.set(table, "S") { _, info in OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: false, stroke: true) }
        OutlineInterpreter.set(table, "s") { _, info in
            OutlineInterpreter.state(info)?.path.closeSubpath()
            OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: false, stroke: true)
        }
        OutlineInterpreter.set(table, "B") { _, info in OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: true, stroke: true) }
        OutlineInterpreter.set(table, "B*") { _, info in OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: true, stroke: true, evenOdd: true) }
        OutlineInterpreter.set(table, "b") { _, info in
            OutlineInterpreter.state(info)?.path.closeSubpath()
            OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: true, stroke: true)
        }
        OutlineInterpreter.set(table, "b*") { _, info in
            OutlineInterpreter.state(info)?.path.closeSubpath()
            OutlineInterpreter.paintPath(OutlineInterpreter.state(info), fill: true, stroke: true, evenOdd: true)
        }
        OutlineInterpreter.set(table, "n") { _, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            if st.clipPending {
                OutlineInterpreter.applyClip(st)
            }
            st.path = CGMutablePath(); st.clipPending = false
        }
        OutlineInterpreter.set(table, "W") { _, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            st.clipPending = true; st.clipRuleEvenOdd = false
        }
        OutlineInterpreter.set(table, "W*") { _, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            st.clipPending = true; st.clipRuleEvenOdd = true
        }

        // 颜色
        OutlineInterpreter.set(table, "rg") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 3) else { return }
            st.fillColor = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [v[0], v[1], v[2], 1]) ?? CGColor(gray: 0, alpha: 1)
        }
        OutlineInterpreter.set(table, "RG") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 3) else { return }
            st.strokeColor = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [v[0], v[1], v[2], 1]) ?? CGColor(gray: 0, alpha: 1)
        }
        OutlineInterpreter.set(table, "g") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.fillColor = CGColor(gray: v[0], alpha: 1)
        }
        OutlineInterpreter.set(table, "G") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.strokeColor = CGColor(gray: v[0], alpha: 1)
        }
        OutlineInterpreter.set(table, "k") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 4) else { return }
            let cs = CGColorSpaceCreateDeviceCMYK()
            let c = Double(v[0]), m = Double(v[1]), y = Double(v[2]), k = Double(v[3])
            let r = (1 - c) * (1 - k), gg = (1 - m) * (1 - k), b = (1 - y) * (1 - k)
            st.fillColor = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, gg, b, 1]) ?? CGColor(gray: 0, alpha: 1)
            _ = cs
        }
        OutlineInterpreter.set(table, "K") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 4) else { return }
            let c = Double(v[0]), m = Double(v[1]), y = Double(v[2]), k = Double(v[3])
            let r = (1 - c) * (1 - k), gg = (1 - m) * (1 - k), b = (1 - y) * (1 - k)
            st.strokeColor = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, gg, b, 1]) ?? CGColor(gray: 0, alpha: 1)
        }
        OutlineInterpreter.set(table, "cs") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var namePtr: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &namePtr), let np = namePtr {
                st.colorSpace = OutlineInterpreter.colorSpaceFromName(String(cString: np), resources: st.resources) ?? st.colorSpace
            }
        }
        OutlineInterpreter.set(table, "CS") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var namePtr: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &namePtr), let np = namePtr {
                st.colorSpace = OutlineInterpreter.colorSpaceFromName(String(cString: np), resources: st.resources) ?? st.colorSpace
            }
        }
        OutlineInterpreter.set(table, "sc") { scanner, info in OutlineInterpreter.popColorComponents(scanner, info, stroke: false, symbol: false) }
        OutlineInterpreter.set(table, "scn") { scanner, info in OutlineInterpreter.popColorComponents(scanner, info, stroke: false, symbol: true) }
        OutlineInterpreter.set(table, "SC") { scanner, info in OutlineInterpreter.popColorComponents(scanner, info, stroke: true, symbol: false) }
        OutlineInterpreter.set(table, "SCN") { scanner, info in OutlineInterpreter.popColorComponents(scanner, info, stroke: true, symbol: true) }

        // 文本：只记录（不重放文字），绘制矢量轮廓
        OutlineInterpreter.set(table, "BT") { _, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            st.textMatrix = .identity; st.lineMatrix = .identity; st.inText = true
        }
        OutlineInterpreter.set(table, "ET") { _, info in
            OutlineInterpreter.state(info)?.inText = false
        }
        OutlineInterpreter.set(table, "Tf") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var sz: CGPDFReal = 12
            var namePtr: UnsafePointer<CChar>?
            if CGPDFScannerPopNumber(scanner, &sz), CGPDFScannerPopName(scanner, &namePtr), let np = namePtr {
                st.fontKey = String(cString: np); st.fontSize = abs(CGFloat(sz))
            }
        }
        OutlineInterpreter.set(table, "Tm") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let m = OutlineInterpreter.popMatrix(scanner) else { return }
            st.textMatrix = m; st.lineMatrix = m
        }
        OutlineInterpreter.set(table, "Td") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 2) else { return }
            let next = CGAffineTransform(translationX: v[0], y: v[1]).concatenating(st.lineMatrix)
            st.lineMatrix = next; st.textMatrix = next
        }
        OutlineInterpreter.set(table, "TD") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 2) else { return }
            st.textLeading = -v[1]
            let next = CGAffineTransform(translationX: v[0], y: v[1]).concatenating(st.lineMatrix)
            st.lineMatrix = next; st.textMatrix = next
        }
        OutlineInterpreter.set(table, "T*") { _, info in
            OutlineInterpreter.state(info)?.advanceLine()
        }
        OutlineInterpreter.set(table, "TL") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.textLeading = v[0]
        }
        OutlineInterpreter.set(table, "Tc") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.charSpacing = v[0]
        }
        OutlineInterpreter.set(table, "Tw") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.wordSpacing = v[0]
        }
        OutlineInterpreter.set(table, "Tz") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.horizScale = max(0.01, v[0] / 100)
        }
        OutlineInterpreter.set(table, "Ts") { scanner, info in
            guard let st = OutlineInterpreter.state(info), let v = OutlineInterpreter.popNumbers(scanner, 1) else { return }
            st.rise = v[0]
        }
        OutlineInterpreter.set(table, "Tr") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var v: CGPDFInteger = 0
            if CGPDFScannerPopInteger(scanner, &v) { st.renderMode = Int(v) }
        }
        OutlineInterpreter.set(table, "Tj") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var str: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &str), let s = str {
                st.drawText(OutlineInterpreter.decodePDFString(s, fontKey: st.fontKey, resources: st.resources))
            }
        }
        OutlineInterpreter.set(table, "TJ") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var arr: CGPDFArrayRef?
            if CGPDFScannerPopArray(scanner, &arr), let arr { st.drawTextArray(arr, resources: st.resources) }
        }
        OutlineInterpreter.set(table, "'") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            st.advanceLine()
            var str: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &str), let s = str {
                st.drawText(OutlineInterpreter.decodePDFString(s, fontKey: st.fontKey, resources: st.resources))
            }
        }
        OutlineInterpreter.set(table, "\"") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var str: CGPDFStringRef?
            var wordSp: CGPDFReal = 0, charSp: CGPDFReal = 0
            if CGPDFScannerPopString(scanner, &str), CGPDFScannerPopNumber(scanner, &wordSp), CGPDFScannerPopNumber(scanner, &charSp) {
                st.wordSpacing = CGFloat(wordSp); st.charSpacing = CGFloat(charSp)
            }
            st.advanceLine()
            if let str { st.drawText(OutlineInterpreter.decodePDFString(str, fontKey: st.fontKey, resources: st.resources)) }
        }
        // XObject
        OutlineInterpreter.set(table, "Do") { scanner, info in
            guard let st = OutlineInterpreter.state(info) else { return }
            var namePtr: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &namePtr), let np = namePtr {
                OutlineInterpreter.drawXObject(st, name: String(cString: np))
            }
        }
        return table
    }

    private static func set(_ table: CGPDFOperatorTableRef, _ name: String, _ fn: @escaping @convention(c) (CGPDFScannerRef, UnsafeMutableRawPointer?) -> Void) {
        CGPDFOperatorTableSetCallback(table, name, fn)
    }

    private static func paintPath(_ st: S?, fill: Bool, stroke: Bool, evenOdd: Bool = false) {
        guard let st else { return }
        let path = st.path
        // 建立绘制变换：PDF 用户坐标 → 页面显示坐标
        st.ctx.saveGState()
        st.ctx.concatenate(st.pageToDisplay)
        st.ctx.concatenate(st.ctm)
        if fill {
            st.ctx.addPath(path)
            st.ctx.setFillColor(st.fillColor)
            if evenOdd { st.ctx.fillPath(using: .evenOdd) } else { st.ctx.fillPath() }
        }
        if stroke {
            st.ctx.addPath(path)
            st.ctx.setStrokeColor(st.strokeColor)
            st.ctx.setLineWidth(max(0.01, st.lineWidth))
            st.ctx.setLineCap(st.lineCap); st.ctx.setLineJoin(st.lineJoin)
            st.ctx.strokePath()
        }
        st.ctx.restoreGState()
        // 裁剪操作符 W/W* 需在路径绘制后的持久 GState 中应用（在 save/restore 内 clip 会立即失效）
        if st.clipPending {
            applyClip(st)
            st.clipPending = false
        }
        st.path = CGMutablePath()
    }

    /// 把当前路径作为裁剪区应用到持久 GState（直到 PDF 的 Q 恢复）。直接作用于 ctx 当前状态，
    /// 不包在 save/restore 里，否则 clip 会立即失效。
    private static func applyClip(_ st: S) {
        var transform = st.ctm.concatenating(st.pageToDisplay)
        if let clipped = st.path.copy(using: &transform) {
            st.ctx.addPath(clipped)
            if st.clipRuleEvenOdd { st.ctx.clip(using: .evenOdd) } else { st.ctx.clip() }
        }
    }

    private static func popColorComponents(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?, stroke: Bool, symbol: Bool) {
        guard let st = OutlineInterpreter.state(info) else { return }
        var nums: [CGPDFReal] = []
        // 尽量弹出所有数字
        while true {
            var v: CGPDFReal = 0
            if CGPDFScannerPopNumber(scanner, &v) { nums.insert(CGFloat(v), at: 0) } else { break }
        }
        _ = symbol
        let cs = st.colorSpace
        let comps = cs.numberOfComponents
        guard comps > 0, !nums.isEmpty else { return }
        // 容错：部分 PDF 在 DeviceRGB/CMYK 下只给 1 个值（灰度）或数量不足
        var vals = Array(nums.suffix(comps))
        if vals.count == 1 && comps == 3 { vals = [vals[0], vals[0], vals[0]] }
        if vals.count < comps { vals = Array(repeating: vals.last ?? 0, count: comps) }
        let color: CGColor?
        if comps == 4 {
            let c = Double(vals[0]), m = Double(vals[1]), y = Double(vals[2]), k = Double(vals[3])
            color = CGColor(red: (1 - c) * (1 - k), green: (1 - m) * (1 - k), blue: (1 - y) * (1 - k), alpha: 1)
        } else if comps == 1 {
            color = CGColor(gray: vals[0], alpha: 1)
        } else {
            color = CGColor(colorSpace: cs, components: vals + [1])
        }
        guard let color else { return }
        if stroke { st.strokeColor = color } else { st.fillColor = color }
    }

    private static func colorSpaceFromName(_ name: String, resources: CGPDFDictionaryRef?) -> CGColorSpace? {
        switch name {
        case "DeviceRGB", "RGB": return CGColorSpaceCreateDeviceRGB()
        case "DeviceGray", "G": return CGColorSpaceCreateDeviceGray()
        case "DeviceCMYK", "CMYK": return CGColorSpaceCreateDeviceCMYK()
        default:
            // 解析页面资源 /ColorSpace 命名项（如 /Cs1 指向 [/ICCBased << /N 1|3|4 >>]）
            if let resources,
               let cs = colorSpaceFromResource(name: name, resources: resources) {
                return cs
            }
            return CGColorSpaceCreateDeviceRGB()
        }
    }

    /// 解析命名色彩空间：支持 /ICCBased N、/CalGray、/CalRGB、/DeviceGray/RGB/CMYK、[/Indexed base ...]。
    private static func colorSpaceFromResource(name: String, resources: CGPDFDictionaryRef) -> CGColorSpace? {
        var csDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "ColorSpace", &csDict), let csDict else { return nil }
        var obj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(csDict, name, &obj), let obj else { return nil }
        var namePtr: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(obj, .name, &namePtr), let namePtr {
            let s = String(cString: namePtr)
            switch s {
            case "DeviceGray", "G": return CGColorSpaceCreateDeviceGray()
            case "DeviceRGB", "RGB": return CGColorSpaceCreateDeviceRGB()
            case "DeviceCMYK", "CMYK": return CGColorSpaceCreateDeviceCMYK()
            default: return nil
            }
        }
        var arr: CGPDFArrayRef?
        guard CGPDFObjectGetValue(obj, .array, &arr), let arr else { return nil }
        var kindPtr: UnsafePointer<CChar>?
        guard CGPDFArrayGetName(arr, 0, &kindPtr), let kindPtr else { return nil }
        switch String(cString: kindPtr) {
        case "ICCBased":
            var ref: CGPDFObjectRef?
            var comps = 3
            if CGPDFArrayGetObject(arr, 1, &ref), let ref {
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(ref, .stream, &stream), let stream, let sd = CGPDFStreamGetDictionary(stream) {
                    var n: CGPDFInteger = 0
                    if CGPDFDictionaryGetInteger(sd, "N", &n), n > 0 { comps = Int(n) }
                }
            }
            switch comps {
            case 1: return CGColorSpaceCreateDeviceGray()
            case 4: return CGColorSpaceCreateDeviceCMYK()
            default: return CGColorSpaceCreateDeviceRGB()
            }
        case "CalGray": return CGColorSpaceCreateDeviceGray()
        case "CalRGB": return CGColorSpaceCreateDeviceRGB()
        case "DeviceGray": return CGColorSpaceCreateDeviceGray()
        case "DeviceRGB": return CGColorSpaceCreateDeviceRGB()
        case "DeviceCMYK": return CGColorSpaceCreateDeviceCMYK()
        case "Indexed":
            // 索引色按 1 分量处理（无法完整解码调色板时回退 RGB）
            return CGColorSpaceCreateDeviceRGB()
        default:
            return nil
        }
    }

    private static func applyExtGState(_ st: S, name: String) {
        guard let resources = st.resources else { return }
        var egs: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "ExtGState", &egs), let egs else { return }
        var obj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(egs, name, &obj), let obj else { return }
        var dict: CGPDFDictionaryRef?
        guard CGPDFObjectGetValue(obj, .dictionary, &dict), let d = dict else { return }
        var alpha: CGPDFReal = 1
        if CGPDFDictionaryGetNumber(d, "ca", &alpha) { st.ctx.setAlpha(CGFloat(alpha)) }
        var lw: CGPDFReal = 0
        if CGPDFDictionaryGetNumber(d, "LW", &lw) { st.lineWidth = CGFloat(lw); st.ctx.setLineWidth(st.lineWidth) }
    }

    private static func drawXObject(_ st: S, name: String) {
        guard let resources = st.resources else { return }
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return }
        var obj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(xobjects, name, &obj), let obj else { return }
        var stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(obj, .stream, &stream), let stream, let sd = CGPDFStreamGetDictionary(stream) else { return }
        var subtypePtr: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(sd, "Subtype", &subtypePtr), let sp = subtypePtr else { return }
        let subtype = String(cString: sp)
        if subtype == "Form" {
            let id = UInt(bitPattern: unsafeBitCast(stream, to: UnsafeRawPointer.self))
            guard !st.visitedForms.contains(id), st.depth < st.maxDepth else { return }
            st.visitedForms.insert(id)
            // Form 矩阵
            var matrix = CGAffineTransform.identity
            var arr: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(sd, "Matrix", &arr), let arr {
                var vals: [CGFloat] = []
                for i in 0..<min(6, CGPDFArrayGetCount(arr)) {
                    var n: CGPDFReal = 0
                    if CGPDFArrayGetNumber(arr, i, &n) { vals.append(CGFloat(n)) }
                }
                if vals.count == 6 {
                    matrix = CGAffineTransform(a: vals[0], b: vals[1], c: vals[2], d: vals[3], tx: vals[4], ty: vals[5])
                }
            }
            let savedCTM = st.ctm
            st.ctm = matrix.concatenating(st.ctm)
            st.depth += 1
            let savedResources = st.resources
            var formRes: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(sd, "Resources", &formRes), let fr = formRes { st.resources = fr }
            let cs = CGPDFContentStreamCreateWithStream(stream, st.resources ?? resources, unsafeBitCast(0, to: CGPDFContentStreamRef.self))
            let table = OutlineInterpreter.makeTable()
            let scanner = CGPDFScannerCreate(cs, table, Unmanaged.passUnretained(st).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
            CGPDFOperatorTableRelease(table)
            CGPDFContentStreamRelease(cs)
            st.resources = savedResources
            st.depth -= 1
            st.ctm = savedCTM
            return
        }
        guard subtype == "Image" else { return }
        var width: CGPDFInteger = 0, height: CGPDFInteger = 0
        CGPDFDictionaryGetInteger(sd, "Width", &width)
        CGPDFDictionaryGetInteger(sd, "Height", &height)
        guard width > 0, height > 0 else { return }
        var fmt = CGPDFDataFormat.raw
        guard let raw = CGPDFStreamCopyData(stream, &fmt) else { return }
        let data = raw as Data
        var cg: CGImage?
        if fmt.rawValue == CGPDFDataFormat.jpegEncoded.rawValue || fmt.rawValue == CGPDFDataFormat.JPEG2000.rawValue {
            if let src = CGImageSourceCreateWithData(data as CFData, nil) {
                cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
            }
        }
        if cg == nil {
            cg = decodeSimpleImage(data: data, dict: sd, width: Int(width), height: Int(height))
        }
        guard let image = cg else {
            st.hadUnsupported = true
            return
        }
        // 图像单位方形映射到 CTM
        st.ctx.saveGState()
        st.ctx.concatenate(st.pageToDisplay)
        st.ctx.concatenate(st.ctm)
        // Quartz 以左下原点绘制图像，与 PDF 图像坐标系一致，无需翻转（翻转会导致上下颠倒）
        st.ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        st.ctx.restoreGState()
    }

    static func decodeSimpleImage(data: Data, dict: CGPDFDictionaryRef, width: Int, height: Int) -> CGImage? {
        var bpc: CGPDFInteger = 8
        CGPDFDictionaryGetInteger(dict, "BitsPerComponent", &bpc)
        guard bpc == 8 else { return nil }
        var comps = 3
        var cs: CGColorSpace? = CGColorSpaceCreateDeviceRGB()
        var namePtr: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(dict, "ColorSpace", &namePtr), let np = namePtr {
            switch String(cString: np) {
            case "DeviceGray", "G": comps = 1; cs = CGColorSpaceCreateDeviceGray()
            case "DeviceCMYK", "CMYK": comps = 4; cs = CGColorSpaceCreateDeviceCMYK()
            default: comps = 3; cs = CGColorSpaceCreateDeviceRGB()
            }
        }
        guard let space = cs else { return nil }
        let bytesPerRow = width * comps
        guard data.count >= bytesPerRow * height else { return nil }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: comps * 8,
                       bytesPerRow: bytesPerRow, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func decodePDFString(_ str: CGPDFStringRef, fontKey: String, resources: CGPDFDictionaryRef?) -> String {
        // 优先通过 PDFKit? CGPDF 无法直接取 ToUnicode；使用 CGPDFStringCopyTextString（存在 ToUnicode 时准确）
        if let cf = CGPDFStringCopyTextString(str) { return cf as String }
        let len = CGPDFStringGetLength(str)
        guard let ptr = CGPDFStringGetBytePtr(str), len > 0 else { return "" }
        let data = Data(bytes: ptr, count: len)
        return String(data: data, encoding: .isoLatin1) ?? ""
    }
}

extension OutlineInterpreterState {
    func advanceLine() {
        let next = CGAffineTransform(translationX: 0, y: -textLeading).concatenating(lineMatrix)
        lineMatrix = next; textMatrix = next
    }

    func drawText(_ text: String) {
        hadText = true
        guard !text.isEmpty else { return }
        let info = fonts[fontKey]
        let baseName = info?.baseFont ?? fontKey
        if skipTextGlyphs {
            // 初始扫描阶段记录缺失字体文本与页面坐标框（PDFKit 之后会把字体替换成系统兜底字体，无法再靠字体名识别）
            if !baseName.isEmpty, !OutlineService.isLikelyInstalledFont(baseName) {
                missingFontRegions.append(MissingFontRegion(text: text, bounds: textBoundsInPage(for: text)))
            }
            let approxWidth = CGFloat(text.count) * fontSize * 0.5
            textMatrix = CGAffineTransform(translationX: approxWidth, y: 0).concatenating(textMatrix)
            lineMatrix = CGAffineTransform(translationX: approxWidth, y: 0).concatenating(lineMatrix)
            return
        }
        let resolved = OutlineService.resolveFont(named: baseName)
        let combined = textMatrix.concatenating(ctm)
        let scale = hypot(combined.c, combined.d)
        let fontSizePt = max(0.5, fontSize * scale)
        let cjk = text.unicodeScalars.contains { $0.value > 0x2E80 }
        let font: NSFont
        if let resolved {
            font = NSFont(descriptor: resolved.fontDescriptor, size: fontSizePt) ?? resolved
        } else if cjk {
            font = NSFont(name: "PingFang SC", size: fontSizePt) ?? NSFont.systemFont(ofSize: fontSizePt)
        } else if let sys = NSFont(name: "Helvetica", size: fontSizePt) {
            font = sys
        } else {
            font = NSFont.systemFont(ofSize: fontSizePt)
        }
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr as CFAttributedString)
        ctx.saveGState()
        ctx.concatenate(pageToDisplay)
        ctx.concatenate(combined)
        ctx.translateBy(x: 0, y: rise)
        ctx.scaleBy(x: horizScale, y: 1)
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        let fill = (renderMode == 0 || renderMode == 2)
        let stroke = (renderMode == 1 || renderMode == 2)
        for run in runs {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard let ctFont = attrs[kCTFontAttributeName] as! CTFont? else { continue }
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            for gi in 0..<count {
                guard glyphs[gi] != 0, let path = CTFontCreatePathForGlyph(ctFont, glyphs[gi], nil) else { continue }
                ctx.saveGState()
                ctx.translateBy(x: positions[gi].x, y: positions[gi].y)
                if fill {
                    ctx.setFillColor(fillColor)
                    ctx.addPath(path)
                    ctx.fillPath()
                }
                if stroke {
                    ctx.setStrokeColor(strokeColor)
                    ctx.setLineWidth(max(0.25, lineWidth))
                    ctx.addPath(path)
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
        // 推进文本矩阵（简化：按估算宽度前进，供可能连续绘制的坐标正确）
        let approxWidth = CGFloat(text.count) * fontSize * 0.5
        textMatrix = CGAffineTransform(translationX: approxWidth, y: 0).concatenating(textMatrix)
        lineMatrix = CGAffineTransform(translationX: approxWidth, y: 0).concatenating(lineMatrix)
    }

    /// 估算当前文本（在当前 textMatrix/ctm 下）映射到页面空间的包围框。
    func textBoundsInPage(for text: String) -> CGRect {
        let combined = textMatrix.concatenating(ctm)
        // PDF 文本渲染矩阵：先按字号/水平缩放/rise 变换，再应用 textMatrix 与 ctm
        let renderMatrix = CGAffineTransform(a: fontSize * horizScale, b: 0, c: 0, d: fontSize, tx: 0, ty: rise)
            .concatenating(combined)
        let emWidth = max(0.3, CGFloat(text.count) * 0.5)
        let local = CGRect(x: 0, y: -0.22, width: emWidth, height: 1.2)
        let corners = [
            CGPoint(x: local.minX, y: local.minY),
            CGPoint(x: local.maxX, y: local.minY),
            CGPoint(x: local.minX, y: local.maxY),
            CGPoint(x: local.maxX, y: local.maxY),
        ].map { $0.applying(renderMatrix) }
        let xs = corners.map { $0.x }, ys = corners.map { $0.y }
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    func drawTextArray(_ array: CGPDFArrayRef, resources: CGPDFDictionaryRef?) {
        var combined = ""
        for i in 0..<CGPDFArrayGetCount(array) {
            var str: CGPDFStringRef?
            if CGPDFArrayGetString(array, i, &str), let s = str {
                combined += OutlineInterpreter.decodePDFString(s, fontKey: fontKey, resources: resources)
            }
        }
        if !combined.isEmpty { drawText(combined) }
    }
}
