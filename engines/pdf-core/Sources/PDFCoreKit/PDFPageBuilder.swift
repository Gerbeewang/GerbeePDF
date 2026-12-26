// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AppKit

/// 用 CoreGraphics 把图片构造成 PDF 页面。
public enum PDFPageBuilder {

    /// 将图片（JPG/PNG/HEIC/TIFF 等）转成单个 PDF 页面。
    /// 页面尺寸 = 图片像素尺寸（按 72 DPI 基准，1px = 1pt）；保留原始分辨率与 EXIF 方向。
    public static func imagePage(url: URL) throws -> PDFPage {
        guard ImageSupport.isSupportedImage(url) else {
            throw PDFEngineError.unsupported("不是支持的图片格式：\(url.lastPathComponent)")
        }
        guard let image = ImageSupport.orientedCGImage(from: url) else {
            throw PDFEngineError.cannotOpen(url.lastPathComponent)
        }
        let pageSize = CGSize(width: max(1, image.width), height: max(1, image.height))
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw PDFEngineError.cannotOpen(url.lastPathComponent)
        }
        ctx.beginPDFPage(nil)
        ctx.draw(image, in: CGRect(origin: .zero, size: pageSize))
        ctx.endPDFPage()
        ctx.closePDF()

        guard let doc = PDFDocument(data: data as Data), let page = doc.page(at: 0) else {
            throw PDFEngineError.cannotOpen(url.lastPathComponent)
        }
        // 返回从独立文档拷贝的页面，避免依赖临时文档生命周期
        return (page.copy() as? PDFPage) ?? page
    }

    /// 将多张图片合并为一个多页 PDF 文件（保持顺序与原始像素尺寸）。
    /// 逐张解码、绘制并释放，避免整批位图同时驻留内存。
    public static func writeImagePDF(images: [URL], outputURL: URL) throws {
        guard !images.isEmpty else { throw PDFEngineError.emptyDocument }
        // 仅用图片头信息校验第一张图片，避免重复解码（BUG-17）
        let firstSize = ImageSupport.imagePixelSize(images[0])
            ?? CGSize(width: 595, height: 842)
        guard firstSize.width > 0, firstSize.height > 0 else {
            throw PDFEngineError.cannotOpen(images[0].lastPathComponent)
        }
        var defaultBox = CGRect(origin: .zero, size: firstSize)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw PDFEngineError.writeFailed(outputURL.lastPathComponent)
        }
        var wrote = 0
        for url in images {
            autoreleasepool {
                guard let image = ImageSupport.orientedCGImage(from: url) else { return }
                let size = CGSize(width: max(1, image.width), height: max(1, image.height))
                var pageBox = CGRect(origin: .zero, size: size)
                let boxData = NSData(bytes: &pageBox, length: MemoryLayout<CGRect>.size)
                ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                ctx.draw(image, in: pageBox)
                ctx.endPDFPage()
                wrote += 1
            }
        }
        ctx.closePDF()
        guard wrote > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw PDFEngineError.cannotOpen(images[0].lastPathComponent)
        }
    }
}
