// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

/// 引擎统一错误类型。所有面向用户的错误都带中文描述。
public enum PDFEngineError: LocalizedError, Sendable {
    case fileNotFound(String)
    case cannotOpen(String)
    case passwordRequired
    case wrongPassword
    case emptyDocument
    case invalidPageIndex(Int)
    case invalidSelection(String)
    case writeFailed(String)
    case unsupported(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let p): return "找不到文件：\(p)"
        case .cannotOpen(let p): return "无法打开 PDF：\(p)"
        case .passwordRequired: return "该 PDF 已加密，需要输入打开密码"
        case .wrongPassword: return "密码错误，无法解密该 PDF"
        case .emptyDocument: return "文档没有可用的页面"
        case .invalidPageIndex(let i): return "页码超出范围：\(i + 1)"
        case .invalidSelection(let m): return "选择无效：\(m)"
        case .writeFailed(let m): return "写入失败：\(m)"
        case .unsupported(let m): return "暂不支持：\(m)"
        case .cancelled: return "操作已取消"
        }
    }
}
