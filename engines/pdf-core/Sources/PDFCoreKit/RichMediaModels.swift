// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics

/// PDF 富媒体对象类型（与截图工具栏对应，并补充「视频/音频」分离入口）。
public enum RichMediaKind: String, Codable, CaseIterable, Sendable {
    case video       // 添加视频（Screen + Rendition / MediaClipData 内嵌视频，同时兼容 RichMedia 读取）
    case sound       // 添加声音（Screen + Rendition 音频 + 附件/文件规范；读取兼容 /Sound 与 RichMedia Sound）
    case threeD      // 添加 3D（/3D 注释 + /3DD U3D/PRC 流 + /3DA 激活配置）
    case button      // 添加按钮（/Widget /FT /Btn /Ff 65536 pushbutton + 矢量外观流 + 动作）
    case fileAttachment // 附件图标（/FileAttachment，仅做管理/提取兜底）

    public var displayName: String {
        switch self {
        case .video: return "视频"
        case .sound: return "声音"
        case .threeD: return "3D 模型"
        case .button: return "按钮"
        case .fileAttachment: return "附件"
        }
    }

    public var defaultToolbarTitle: String {
        switch self {
        case .video: return "添加视频"
        case .sound: return "添加声音"
        case .threeD: return "添加 3D"
        case .button: return "添加按钮"
        case .fileAttachment: return "添加附件"
        }
    }
}

/// 按钮点击动作类型。
public enum RichMediaButtonAction: String, Codable, CaseIterable, Sendable {
    case none           // 仅视觉按钮（点击在 GerbeePDF 内显示提示）
    case playMedia      // 播放页面指定富媒体对象（写 Rendition OP=4/0；或 RichMediaExecute）
    case pauseMedia     // 暂停指定富媒体（Rendition OP=2）
    case stopMedia      // 停止指定富媒体（Rendition OP=1）
    case openURL        // 打开网址（URI 动作）
    case goToPage       // 跳转到指定页（GoTo 动作）
    case openFile       // 打开内嵌附件文件（Launch 动作指向内嵌文件）

    public var displayName: String {
        switch self {
        case .none: return "无动作（仅展示）"
        case .playMedia: return "播放富媒体对象"
        case .pauseMedia: return "暂停播放"
        case .stopMedia: return "停止播放"
        case .openURL: return "打开网页链接"
        case .goToPage: return "跳转到指定页"
        case .openFile: return "打开绑定的内嵌附件"
        }
    }
}

/// 页面上的一个富媒体对象（左下角原点的页面显示坐标 pt，已应用 /Rotate 与 MediaBox 归一化）。
public struct RichMediaObject: Identifiable, Codable, Equatable, Sendable {
    /// 批注唯一名（/NM）或内部生成 ID（仅用于本次内存草稿时）。
    public var id: String
    public var kind: RichMediaKind
    public var pageIndex: Int
    /// 显示坐标（0-based 左上角为 X 原点的阅读视觉坐标，但 Y 轴仍向上以与 PDFKit/CG 一致；本项目统一为「左下角原点、已旋转显示坐标」）
    public var rect: CGRect
    /// 标题 / 按钮文案 / 文件名标签
    public var title: String
    /// 内嵌原始文件名（如 intro.mp4 / bgm.mp3 / model.u3d）
    public var fileName: String
    /// MIME 类型，例如 video/mp4、audio/mpeg、model/u3d
    public var mimeType: String
    /// 内嵌文件大小（字节）
    public var fileSize: Int64
    /// 批注在 PDF 中的间接对象号（持久化对象才有；未落盘草稿为 nil）
    public var annotationObjectNumber: Int?
    /// 内嵌文件流（EmbeddedFile / Sound / 3DD）间接对象号，用于提取与播放
    public var mediaStreamObjectNumber: Int?
    /// 按钮相关配置
    public var buttonAction: RichMediaButtonAction
    public var targetMediaID: String?
    public var targetURL: String
    public var targetPageIndex: Int
    public var fillColorHex: String
    public var autoActivate: Bool
    /// 3D 模型流格式（u3d 或 prc）
    public var modelFormat: String?
    /// 声音批注的采样参数（仅 subtype=/Sound 的旧式 PCM 流使用）
    public var soundSampleRate: Int?
    public var soundChannels: Int?
    public var soundBitsPerSample: Int?
    /// 草稿态：本地待嵌入的媒体文件 URL（新增对象时设置；已持久化对象为 nil）
    public var sourceFileURL: URL?
    /// 草稿态：视频封面 JPEG 数据（新增视频时截取，写入 /AP 外观流后无需持久化在内存）
    public var posterJPEGData: Data?

    public init(id: String = UUID().uuidString,
                kind: RichMediaKind,
                pageIndex: Int,
                rect: CGRect,
                title: String = "",
                fileName: String = "",
                mimeType: String = "",
                fileSize: Int64 = 0,
                annotationObjectNumber: Int? = nil,
                mediaStreamObjectNumber: Int? = nil,
                buttonAction: RichMediaButtonAction = .none,
                targetMediaID: String? = nil,
                targetURL: String = "",
                targetPageIndex: Int = 0,
                fillColorHex: String = "#2563EB",
                autoActivate: Bool = false,
                modelFormat: String? = nil,
                soundSampleRate: Int? = nil,
                soundChannels: Int? = nil,
                soundBitsPerSample: Int? = nil,
                sourceFileURL: URL? = nil,
                posterJPEGData: Data? = nil) {
        self.id = id
        self.kind = kind
        self.pageIndex = pageIndex
        self.rect = rect
        self.title = title
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.annotationObjectNumber = annotationObjectNumber
        self.mediaStreamObjectNumber = mediaStreamObjectNumber
        self.buttonAction = buttonAction
        self.targetMediaID = targetMediaID
        self.targetURL = targetURL
        self.targetPageIndex = targetPageIndex
        self.fillColorHex = fillColorHex
        self.autoActivate = autoActivate
        self.modelFormat = modelFormat
        self.soundSampleRate = soundSampleRate
        self.soundChannels = soundChannels
        self.soundBitsPerSample = soundBitsPerSample
        self.sourceFileURL = sourceFileURL
        self.posterJPEGData = posterJPEGData
    }

    public var isVideo: Bool {
        kind == .video || mimeType.hasPrefix("video/")
    }

    public var isAudioOnly: Bool {
        kind == .sound || (mimeType.hasPrefix("audio/") && kind != .button)
    }
}

/// 从 PDF 页面上解析出的富媒体草稿（含新增、移动/缩放、删除、按钮参数修改）。
public struct RichMediaPageDraft: Sendable {
    /// 完整目标对象列表（key = 页码）
    public var objectsByPage: [Int: [RichMediaObject]]
    public var modifiedPageIndices: Set<Int>
    public init(objectsByPage: [Int: [RichMediaObject]] = [:], modifiedPageIndices: Set<Int> = []) {
        self.objectsByPage = objectsByPage
        self.modifiedPageIndices = modifiedPageIndices
    }
}

public enum RichMediaError: LocalizedError {
    case unsupportedFormat(String)
    case fileTooLarge(Int64) // 保留以兼容旧枚举签名，业务路径已移除 512MB 上限
    case targetNotFound
    case invalidPage
    case missingPayload(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let msg): return msg
        case .fileTooLarge(let size):
            return String(format: "文件写入受存储空间限制（%.1f MB）。", Double(size) / 1024.0 / 1024.0)
        case .targetNotFound: return "未找到绑定的目标富媒体对象，请先重新选择目标。"
        case .invalidPage: return "页码无效"
        case .missingPayload(let name): return "找不到内嵌媒体数据：\(name)"
        }
    }
}
