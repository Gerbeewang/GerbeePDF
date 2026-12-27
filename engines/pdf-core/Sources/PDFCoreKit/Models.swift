// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics

/// 页面尺寸（单位：pt，已考虑页面旋转）。
public struct PageSize: Equatable, Sendable, Codable {
    public var width: CGFloat
    public var height: CGFloat

    public init(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }
}

/// 文档概要信息（用于 UI 展示，不持有页面数据）。
public struct DocumentSummary: Equatable, Sendable {
    public var pageCount: Int
    public var firstPageSize: PageSize?
    public var isLocked: Bool
    public var isEncrypted: Bool
    public var title: String?
    public var author: String?
    public var creator: String?
    public var producer: String?
    public var creationDate: Date?
    public var modificationDate: Date?
    public var subject: String?
    public var keywords: [String]
    public var fileSizeBytes: Int64

    public init(pageCount: Int = 0, firstPageSize: PageSize? = nil, isLocked: Bool = false,
                isEncrypted: Bool = false, title: String? = nil, author: String? = nil,
                creator: String? = nil, producer: String? = nil, creationDate: Date? = nil,
                modificationDate: Date? = nil, subject: String? = nil, keywords: [String] = [],
                fileSizeBytes: Int64 = 0) {
        self.pageCount = pageCount
        self.firstPageSize = firstPageSize
        self.isLocked = isLocked
        self.isEncrypted = isEncrypted
        self.title = title
        self.author = author
        self.creator = creator
        self.producer = producer
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.subject = subject
        self.keywords = keywords
        self.fileSizeBytes = fileSizeBytes
    }
}

/// 导出图片格式。
public enum ExportImageFormat: String, CaseIterable, Sendable, Codable {
    case png
    case jpeg
    case tiff

    public var displayName: String {
        switch self {
        case .png: return "PNG（无损）"
        case .jpeg: return "JPG（有损，体积更小）"
        case .tiff: return "TIFF（无损，印刷常用）"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .tiff: return "tiff"
        }
    }
}

/// 导出图片选项。
public struct ExportImageOptions: Sendable {
    /// 输出位置：目录（按页生成多张图片）或单文件路径（仅单页导出时可用）。
    public var outputDirectory: URL
    /// 分辨率（每英寸像素数）。72 ≈ 原始 PDF 尺寸。
    public var dpi: CGFloat
    public var format: ExportImageFormat
    /// JPEG 质量 0.1 ~ 1.0，PNG 忽略。
    public var jpegQuality: CGFloat
    /// 仅导出指定页码（0-based）；nil 表示全部。
    public var pageIndices: [Int]?
    /// 文件前缀，例如 "report" -> report-001.png。
    public var fileNamePrefix: String?
    /// 透明背景（仅 PNG 有意义；false 时铺白底）。
    public var transparentBackground: Bool
    /// 灰度导出。
    public var grayscale: Bool

    public init(outputDirectory: URL, dpi: CGFloat = 150, format: ExportImageFormat = .png,
                jpegQuality: CGFloat = 0.85, pageIndices: [Int]? = nil,
                fileNamePrefix: String? = nil, transparentBackground: Bool = false,
                grayscale: Bool = false) {
        self.outputDirectory = outputDirectory
        self.dpi = dpi
        self.format = format
        self.jpegQuality = jpegQuality
        self.pageIndices = pageIndices
        self.fileNamePrefix = fileNamePrefix
        self.transparentBackground = transparentBackground
        self.grayscale = grayscale
    }
}

/// 单页导出的结果。
public struct ExportedImage: Sendable {
    public var pageIndex: Int
    public var url: URL
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var byteSize: Int64
}

/// 从多个来源提取页面的描述：支持 PDF 页范围、图片转页、外部 PDF 整页。
public enum PageSource: Sendable {
    /// 直接使用某个 PDF 文件里的页面（整本或部分）。
    case pdf(url: URL, pages: [Int], password: String?)
    /// 将图片（JPG/PNG 等）转成一页（按图片原始像素尺寸建立页面）。
    case image(url: URL)
    /// 复用当前文档的某一页（复制）。
    case page(PDFPageRef)
}

/// 页面引用：源文件 + 页索引 + 旋转。
public struct PDFPageRef: Sendable, Equatable, Codable {
    public var source: URL
    public var pageIndex: Int
    /// 附加旋转角度（0/90/180/270），叠加在源页面旋转之上。
    public var additionalRotation: Int
    /// 打开源 PDF 所需密码（加密文档必填，nil 表示未加密）。
    public var password: String?

    public init(source: URL, pageIndex: Int, additionalRotation: Int = 0, password: String? = nil) {
        self.source = source
        self.pageIndex = pageIndex
        self.additionalRotation = additionalRotation
        self.password = password
    }
}

/// 合并/重组输出选项。
public struct MergeOptions: Sendable {
    public var outputURL: URL
    /// 合并后整体旋转（90/180/270）。
    public var rotation: Int
    /// 可选的输出加密密码（nil 不加密）。
    public var userPassword: String?
    public var ownerPassword: String?

    public init(outputURL: URL, rotation: Int = 0, userPassword: String? = nil, ownerPassword: String? = nil) {
        self.outputURL = outputURL
        self.rotation = rotation
        self.userPassword = userPassword
        self.ownerPassword = ownerPassword
    }
}

/// 搜索命中。
public struct SearchHit: Sendable {
    public var pageIndex: Int
    /// 所在页内的字符偏移。
    public var characterOffset: Int
    public var length: Int
    public var snippet: String
    /// 命中文本在页面上的矩形（pt，PDF 坐标系；可能为空表示未定位）。
    public var bounds: [CGRect]
    /// 同页内第几次命中（0-based；用于同一页多处命中的精确定位）。
    public var occurrenceIndex: Int
    /// 命中范围的 UTF-16 长度（与 `PDFPage.selection(for: NSRange)` 的单位一致）。
    public var utf16Length: Int
    /// 页面上实际命中的文本（大小写/空白以页面原文为准，用于单页兜底重定位）。
    public var matchedText: String

    public init(pageIndex: Int, characterOffset: Int, length: Int, snippet: String,
                bounds: [CGRect] = [], occurrenceIndex: Int = 0, utf16Length: Int = 0,
                matchedText: String = "") {
        self.pageIndex = pageIndex
        self.characterOffset = characterOffset
        self.length = length
        self.snippet = snippet
        self.bounds = bounds
        self.occurrenceIndex = occurrenceIndex
        self.utf16Length = utf16Length
        self.matchedText = matchedText
    }
}

/// 文本提取结果。
public struct ExtractedText: Sendable {
    public var pageIndex: Int
    public var text: String
}

/// 带进度的任务回调。
public typealias ProgressHandler = @Sendable (Double) -> Void
