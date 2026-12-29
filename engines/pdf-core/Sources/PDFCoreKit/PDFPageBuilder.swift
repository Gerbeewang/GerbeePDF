// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AppKit

/// 用 CoreGraphics 把图片构造成 PDF 页面。
public enum PDFPageBuilder {

    /// 将图片（JPG/PNG/HEIC/HEIF/WebP/TIFF/BMP/GIF/ICO/AVIF/SVG 等）转成单个 PDF 页面。
    /// 页面尺寸 = 图片像素尺寸（按 72 DPI 基准，1px = 1pt）；保留原始分辨率与 EXIF 方向。
    public static func imagePage(url: URL) throws -> PDFPage {
        let pages = try imagePages(url: url)
        guard let first = pages.first else {
            throw PDFEngineError.cannotOpen(url.lastPathComponent)
        }
        return first
    }

    /// 将图片转为一个或多个 PDF 页面（多页 TIFF 会展开全部帧，ICO 取最大帧，GIF 取首帧）。
    public static func imagePages(url: URL) throws -> [PDFPage] {
        guard ImageSupport.isSupportedImage(url) else {
            throw PDFEngineError.unsupported("不是支持的图片格式：\(url.lastPathComponent)")
        }
        let images = ImageSupport.orientedCGImages(from: url)
        guard !images.isEmpty else {
            throw PDFEngineError.cannotOpen("无法解码图片（当前系统可能缺少对应解码器或文件已损坏）：\(url.lastPathComponent)")
        }
        var pages: [PDFPage] = []
        pages.reserveCapacity(images.count)
        for image in images {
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
            pages.append((page.copy() as? PDFPage) ?? page)
        }
        return pages
    }

    /// 将多张图片合并为一个多页 PDF 文件（保持顺序与原始像素尺寸；多页 TIFF 自动展开全部帧）。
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
                let frames = ImageSupport.orientedCGImages(from: url)
                for image in frames {
                    let size = CGSize(width: max(1, image.width), height: max(1, image.height))
                    var pageBox = CGRect(origin: .zero, size: size)
                    let boxData = NSData(bytes: &pageBox, length: MemoryLayout<CGRect>.size)
                    ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                    ctx.draw(image, in: pageBox)
                    ctx.endPDFPage()
                    wrote += 1
                }
            }
        }
        ctx.closePDF()
        guard wrote > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw PDFEngineError.cannotOpen("无法解码图片（可能格式不受支持或文件已损坏）：\(images[0].lastPathComponent)")
        }
    }
}
