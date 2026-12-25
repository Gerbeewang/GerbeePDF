// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics

/// CoreGraphics 底层 PDF 页面绘制辅助。
///
/// `ctx.drawPDFPage(page)` 不会自动应用页面的 `/Rotate` 旋转角（与 PDFKit 的 `PDFPage.draw` 不同）。
/// 书签重写、修复、水印/页眉页脚、签章合成等使用 CGPDFContext 的路径统一通过本工具绘制，
/// 保证 90°/180°/270° 旋转页面与 MediaBox 原点非零的页面都能正确显示。
public enum CGPDFPageRenderer {

    /// 归一化旋转角（0/90/180/270）。
    public static func normalizedRotation(_ angle: Int) -> Int {
        let r = ((angle % 360) + 360) % 360
        return (r / 90) * 90
    }

    /// 页面「显示尺寸」（旋转 90°/270° 时宽高互换）。
    public static func displaySize(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.mediaBox)
        let rot = normalizedRotation(Int(page.rotationAngle))
        let w = abs(box.width), h = abs(box.height)
        return (rot == 90 || rot == 270) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// 把 CGPDFPage 按显示方向绘制到 rect 内（rect 应保持页面显示比例的尺寸）。
    /// - 自动应用页面 `/Rotate` 旋转；
    /// - 自动把 MediaBox 原点归一到 rect 原点；
    /// - 调用方负责 `beginPDFPage` / `endPDFPage`。
    public static func drawPage(_ page: CGPDFPage, in rect: CGRect, context ctx: CGContext) {
        let box = page.getBoxRect(.mediaBox)
        let w = abs(box.width), h = abs(box.height)
        guard w > 0, h > 0, rect.width > 0, rect.height > 0 else { return }
        let rot = normalizedRotation(Int(page.rotationAngle))
        let dispW = (rot == 90 || rot == 270) ? h : w
        let dispH = (rot == 90 || rot == 270) ? w : h
        let scaleX = rect.width / dispW
        let scaleY = rect.height / dispH
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: scaleX, y: scaleY)
        switch rot {
        case 90:
            // (x', y') -> (y', w - x')
            ctx.translateBy(x: 0, y: w)
            ctx.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0))
        case 180:
            ctx.translateBy(x: w, y: h)
            ctx.rotate(by: .pi)
        case 270:
            // (x', y') -> (h - y', x')
            ctx.translateBy(x: h, y: 0)
            ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0))
        default:
            break
        }
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }
}
