// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import PDFCoreKit
import PDFExtrasKit
import AppKit

/// 打印服务：Cmd+P 与工具栏打印入口。
/// 提供三种打印路径：
/// 1) 直接打印当前文档（系统打印面板，可选页码范围/份数/纸型缩放）；
/// 2) 先做 N 合 1 拼版再打印（省纸）；
/// 3) 先导入 HTML/Word/文本/Markdown 转 PDF 再打印。
@MainActor
public enum PrintService {

    public enum ScalingMode: String, CaseIterable, Sendable {
        case fitPage
        case fitWidth
        case actualSize

        public var displayName: String {
            switch self {
            case .fitPage: return "适应纸张（整页等比缩放）"
            case .fitWidth: return "适应宽度"
            case .actualSize: return "实际大小（100%）"
            }
        }
    }

    /// 打印控制台：集中处理打印命令，方便 Cmd+P / 菜单 / 按钮共用。
    @MainActor
    public final class Console: NSObject {
        public static let shared = Console()

        /// 当前绑定到哪个文档（由主界面与 AppState 更新，确保加密文档已解锁实例可用于打印）。
        public weak var currentPDFView: PDFView?
        public weak var currentDocument: PDFDocument?
        public var currentDocumentURL: URL?

        private override init() {
            super.init()
        }

        /// 按 Cmd+P：若当前有 PDFView 则用 PDFView 打印（保留批注外观）；
        /// 否则优先用已解锁的 currentDocument，避免加密文档在非阅读态打印失败。
        @objc public func printCurrentDocument(_ sender: Any?) {
            if let view = currentPDFView, let doc = view.document {
                let info = defaultPrintInfo(for: doc)
                view.print(with: info, autoRotate: true, pageScaling: scaling(for: info))
            } else if let doc = currentDocument {
                PrintService.print(document: doc, jobTitle: currentDocumentURL?.deletingPathExtension().lastPathComponent)
            } else if let url = currentDocumentURL, let doc = PDFDocument(url: url), !doc.isLocked {
                PrintService.print(document: doc, jobTitle: url.deletingPathExtension().lastPathComponent)
            }
        }

        private func defaultPrintInfo(for doc: PDFDocument) -> NSPrintInfo {
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            if let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, !title.isEmpty {
                info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = nil
            }
            info.horizontalPagination = .fit
            info.verticalPagination = .fit
            info.isHorizontallyCentered = true
            info.isVerticallyCentered = true
            return info
        }

        private func scaling(for info: NSPrintInfo) -> PDFPrintScalingMode {
            .pageScaleToFit
        }
    }

    /// 打印已构建好的 PDF 文档（带系统打印面板）。
    public static func print(document: PDFDocument, jobTitle: String? = nil,
                             scalingMode: PDFPrintScalingMode = .pageScaleToFit) {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        if let op = document.printOperation(for: info, scalingMode: scalingMode, autoRotate: true) {
            if let jobTitle, !jobTitle.isEmpty { op.jobTitle = jobTitle }
            op.showsPrintPanel = true
            op.showsProgressPanel = true
            op.run()
        }
    }

    /// 打印文件路径的 PDF。
    public static func print(url: URL, scalingMode: PDFPrintScalingMode = .pageScaleToFit) {
        guard let doc = PDFDocument(url: url) else { return }
        print(document: doc, jobTitle: url.deletingPathExtension().lastPathComponent, scalingMode: scalingMode)
    }

    /// 把 N 合 1 拼版后的结果输出到临时文件并打印（不污染用户文件夹）。
    public static func buildPrintReadyNUp(url: URL, columns: Int, rows: Int,
                                          landscape: Bool = false, margin: CGFloat = 24,
                                          gap: CGFloat = 8, password: String? = nil) -> URL? {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("gerbee-print-\(UUID().uuidString).pdf")
        let paper = CGSize(width: 595.28, height: 841.89)
        var options = PDFExtrasKitPageBridge.NUpOptions(columns: columns, rows: rows,
                                                        paperSize: paper, landscape: landscape,
                                                        gap: gap, margin: margin)
        options.drawBorder = true
        do {
            try PDFExtrasKitPageBridge.nUp(url: url, options: options, outputURL: tmp, password: password)
            return tmp
        } catch {
            return nil
        }
    }
}

/// 对 PDFExtrasKit 的薄封装（本文件只依赖 Foundation/PDFKit，避免把打印逻辑与面板耦合）。
public enum PDFExtrasKitPageBridge {
    public typealias NUpOptions = PageLayoutService.NUpOptions

    public static func nUp(url: URL, options: NUpOptions, outputURL: URL, password: String? = nil) throws {
        try PageLayoutService.nUp(url: url, options: options, outputURL: outputURL, password: password)
    }
}
