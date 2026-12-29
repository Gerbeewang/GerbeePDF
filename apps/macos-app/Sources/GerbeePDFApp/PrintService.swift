// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import PDFCoreKit
import PDFExtrasKit
import AppKit

/// 打印服务：Cmd+P 与工具栏打印入口。
/// 提供以下打印路径：
/// 1) 直接打印当前文档（GerbeePDF 打印选项 → 系统打印面板，可选页范围/份数/纸型/边距/缩放）；
/// 2) 先做 N 合 1 拼版再打印（省纸）；
/// 3) 直接「另存为 PDF」而不调用打印机（复用同一份打印配置，保证结果与预览一致）。
@MainActor
public enum PrintService {

    public typealias ScalingMode = PrintConfig.Scaling

    /// 已交给系统打印面板、等待延迟清理的批量打印临时 PDF（仅系统临时目录）。
    private static var pendingBatchTemporaries: [URL] = []

    /// 打印控制台：集中处理打印命令，方便 Cmd+P / 菜单 / 按钮共用。
    /// #30 多标签：所有打印方法都接收显式的标签 `AppState`（或当前 key window 的活动标签），
    /// 不再依赖单例 currentPDFView / currentDocumentURL 的“最后一次写入者获胜”。
    @MainActor
    public final class Console: NSObject {
        public static let shared = Console()

        /// 旧单例兼容属性（仅作兜底，不再作为主路径）
        public weak var currentPDFView: PDFView?
        public weak var currentDocument: PDFDocument?
        public var currentDocumentURL: URL?
        public var currentPassword: String?

        private override init() {
            super.init()
        }

        /// 解析活动标签的文档状态：显式传入优先，其次 key window 的活动标签。
        private func resolveState(_ explicit: AppState?) -> AppState? {
            if let explicit { return explicit }
            return WorkspaceCoordinator.shared.activeState
        }

        /// 按 Cmd+P：若当前标签有 PDFView 则用 PDFView 打印（保留批注外观）；
        /// 否则优先用已解锁的 document，避免加密文档在非阅读态打印失败。
        @objc public func printCurrentDocument(_ sender: Any?) {
            printCurrentDocument(sender, state: nil)
        }

        func printCurrentDocument(_ sender: Any?, state explicitState: AppState?) {
            let state = resolveState(explicitState)
            let view = state?.pdfView ?? currentPDFView
            let doc = state?.document ?? currentDocument
            let url = state?.documentURL ?? currentDocumentURL
            if let view, let viewDoc = view.document {
                let config = PrintConfig()
                let prepared = prepareForView(view: view, doc: viewDoc, config: config,
                                              url: state?.documentURL ?? currentDocumentURL,
                                              password: state?.currentPassword)
                let info = makePrintInfo(config: config, document: viewDoc, prepared: prepared != nil)
                view.print(with: info, autoRotate: config.autoRotate, pageScaling: scaling(for: config, sourcePageCount: viewDoc.pageCount, prepared: prepared))
                scheduleCleanup(prepared, state: state)
            } else if let doc {
                PrintService.print(document: doc, jobTitle: url?.deletingPathExtension().lastPathComponent)
            } else if let url, let doc = PDFDocument(url: url), !doc.isLocked {
                PrintService.print(document: doc, jobTitle: url.deletingPathExtension().lastPathComponent)
            }
        }

        /// 按配置打开系统打印面板（有 PDFView 时保留批注外观；否则用 document.printOperation）。
        /// - 返回 true 表示已发起打印（非另存为）。
        @discardableResult
        func printConfigured(config: PrintConfig, jobTitle: String? = nil,
                             saveAs: URL? = nil, state explicitState: AppState? = nil) -> Bool {
            let state = resolveState(explicitState)
            if let saveURL = saveAs {
                return PrintService.saveAsPDF(config: config, to: saveURL,
                                              password: state?.currentPassword,
                                              url: state?.documentURL)
            }
            let view = state?.pdfView ?? currentPDFView
            let doc = state?.document ?? currentDocument
            let url = state?.documentURL ?? currentDocumentURL
            if let view, let viewDoc = view.document {
                let prepared = prepareForView(view: view, doc: viewDoc, config: config,
                                              url: state?.documentURL ?? currentDocumentURL,
                                              password: state?.currentPassword)
                let info = makePrintInfo(config: config, document: viewDoc, prepared: prepared != nil)
                let mode = scaling(for: config, sourcePageCount: viewDoc.pageCount, prepared: prepared)
                view.print(with: info, autoRotate: config.autoRotate, pageScaling: mode)
                scheduleCleanup(prepared, state: state)
                return true
            }
            if let doc = doc ?? url.flatMap({ PDFDocument(url: $0) }) {
                let info = makePrintInfo(config: config, document: doc)
                if let op = doc.printOperation(for: info, scalingMode: scaling(for: config, sourcePageCount: doc.pageCount, prepared: nil),
                                               autoRotate: config.autoRotate) {
                    if let jobTitle, !jobTitle.isEmpty { op.jobTitle = jobTitle }
                    op.showsPrintPanel = true
                    op.showsProgressPanel = true
                    op.run()
                    return true
                }
            }
            return false
        }

        private var pendingPrintCleanup: [URL] = []

        private func makePrintInfo(config: PrintConfig, document: PDFDocument, prepared: Bool = false) -> NSPrintInfo {
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            info.horizontalPagination = .fit
            info.verticalPagination = .fit
            info.isHorizontallyCentered = true
            info.isVerticallyCentered = true
            // 纸张与方向
            if let paper = config.paper == .original ? nil : (config.paper == .custom ? config.customPaperSize : config.paper.portraitSize) {
                let size = resolvedPaperSize(paper: paper, orientation: config.orientation,
                                             document: document)
                info.paperSize = size
                info.orientation = size.width > size.height ? .landscape : .portrait
            }
            // 份数（始终生效）
            info.dictionary()[NSPrintInfo.AttributeKey.copies] = NSNumber(value: max(1, config.copies))
            if !prepared {
                // 未经过 PrintPreparation 预排版时才在系统打印设置上应用边距/缩放，避免对已排版 PDF 双倍叠加
                info.leftMargin = config.margins.left
                info.rightMargin = config.margins.right
                info.topMargin = config.margins.top
                info.bottomMargin = config.margins.bottom
                switch config.scaling {
                case .actualSize:
                    info.scalingFactor = 1.0
                case .custom:
                    info.scalingFactor = max(0.05, min(config.customScalePercent / 100.0, 5.0))
                case .fitPage, .fitWidth:
                    break
                }
            }
            return info
        }

        private func resolvedPaperSize(paper: CGSize, orientation: PrintConfig.Orientation,
                                       document: PDFDocument) -> CGSize {
            let isWide = paper.width > paper.height
            let portrait = isWide ? CGSize(width: paper.height, height: paper.width) : paper
            let landscape = CGSize(width: portrait.height, height: portrait.width)
            switch orientation {
            case .portrait: return portrait
            case .landscape: return landscape
            case .auto:
                let firstDisp = document.page(at: 0).map { PrintPreparation.displaySize(of: $0) } ?? portrait
                return firstDisp.width > firstDisp.height ? landscape : portrait
            }
        }

        /// 若配置需要非默认页范围 / 纸张 / 边距 / 缩放，先用 PrintPreparation 生成临时 PDF，
        /// 再用其进行打印，保证与预览和另存为 PDF 结果一致。
        private func prepareForView(view: PDFView, doc: PDFDocument, config: PrintConfig,
                                    url: URL?, password: String?) -> URL? {
            guard let url else { return nil }
            let needsPreparation = !config.isDefaultForDirectPrint
            guard needsPreparation else { return nil }
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("gerbee-print-\(UUID().uuidString).pdf")
            do {
                _ = try PrintPreparation.preparePDF(url: url, config: config, outputURL: tmp, password: password ?? currentPassword)
                if let preparedDoc = PDFDocument(url: tmp) {
                    view.document = preparedDoc
                }
                return tmp
            } catch {
                return nil
            }
        }

        private func scheduleCleanup(_ url: URL?, state: AppState? = nil) {
            guard let url else { return }
            if let state {
                if let view = state.pdfView { view.document = state.document }
            } else if let doc = currentDocument ?? currentDocumentURL.flatMap({ PDFDocument(url: $0) }) {
                currentPDFView?.document = doc
            }
            // 系统打印面板可能等待用户确认较长时间：延迟清理并挂在应用退出时兜底删除
            pendingPrintCleanup.append(url)
            DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in
                try? FileManager.default.removeItem(at: url)
                self?.pendingPrintCleanup.removeAll { $0 == url }
            }
            // 应用退出时临时打印文件留在系统临时目录，由系统清理；这里仅在打印操作完成后延迟删除
            _ = url
        }

        private func scaling(for config: PrintConfig, sourcePageCount: Int, prepared: URL?) -> PDFPrintScalingMode {
            switch config.scaling {
            case .fitPage: return .pageScaleToFit
            case .fitWidth: return .pageScaleToFit
            case .actualSize: return .pageScaleNone
            case .custom: return .pageScaleNone
            }
        }
    }

    /// 打印已构建好的 PDF 文档（带系统打印面板）。返回是否成功拉起打印操作。
    @discardableResult
    public static func print(document: PDFDocument, jobTitle: String? = nil,
                             scalingMode: PDFPrintScalingMode = .pageScaleToFit,
                             config: PrintConfig? = nil, applyLayout: Bool = true) -> Bool {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        if let config {
            info.dictionary()[NSPrintInfo.AttributeKey.copies] = NSNumber(value: max(1, config.copies))
            if applyLayout {
                if let paper = config.paper == .original ? nil : (config.paper == .custom ? config.customPaperSize : config.paper.portraitSize) {
                    info.paperSize = paper
                    info.orientation = paper.width > paper.height ? .landscape : .portrait
                }
                info.leftMargin = config.margins.left
                info.rightMargin = config.margins.right
                info.topMargin = config.margins.top
                info.bottomMargin = config.margins.bottom
                if config.scaling == .actualSize { info.scalingFactor = 1.0 }
                if config.scaling == .custom { info.scalingFactor = max(0.05, min(config.customScalePercent / 100.0, 5.0)) }
            }
        }
        let mode: PDFPrintScalingMode
        if let config {
            switch config.scaling {
            case .fitPage, .fitWidth: mode = scalingMode == .pageScaleToFit ? .pageScaleToFit : scalingMode
            case .actualSize, .custom: mode = .pageScaleNone
            }
        } else {
            mode = scalingMode
        }
        if let op = document.printOperation(for: info, scalingMode: mode, autoRotate: true) {
            if let jobTitle, !jobTitle.isEmpty { op.jobTitle = jobTitle }
            op.showsPrintPanel = true
            op.showsProgressPanel = true
            op.run()
            return true
        }
        return false
    }

    /// 打印文件路径的 PDF。
    public static func print(url: URL, scalingMode: PDFPrintScalingMode = .pageScaleToFit,
                             config: PrintConfig? = nil, applyLayout: Bool = true) {
        guard let doc = PDFDocument(url: url) else { return }
        print(document: doc, jobTitle: url.deletingPathExtension().lastPathComponent, scalingMode: scalingMode,
              config: config, applyLayout: applyLayout)
    }

    /// 批量打印（#31）：把已静默合并好的临时 PDF 直接交给系统打印面板。
    /// - 不走 `Console` / `currentPDFView` / `currentDocument`，与现有 ⌘P、`PrintSheet` 完全隔离；
    /// - 打印面板关闭（`op.run()` 返回）后才开始 180 秒延迟清理，避免用户在面板停留时间过长导致临时文件被提前删除；
    /// - 临时文件同时登记到退出兜底清单，由 `applicationWillTerminate` 调用 `cleanupPendingBatchTemporaries()` 清理。
    public static func printBatchTemporaryPDF(at url: URL, jobTitle: String) {
        pendingBatchTemporaries.append(url)
        var started = false
        if let doc = PDFDocument(url: url), doc.pageCount > 0 {
            started = print(document: doc, jobTitle: jobTitle)
        }
        if !started {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法打开系统打印面板"
            alert.informativeText = "批量打印临时文件读取或初始化打印任务失败，请检查打印机配置后重试。"
            alert.runModal()
        }
        scheduleTemporaryCleanup(url)
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) {
            pendingBatchTemporaries.removeAll { $0 == url }
        }
    }

    /// 退出兜底：删除尚未到 180 秒清理时间的批量打印临时 PDF。
    public static func cleanupPendingBatchTemporaries() {
        for url in pendingBatchTemporaries {
            try? FileManager.default.removeItem(at: url)
        }
        pendingBatchTemporaries.removeAll()
    }

    /// 打印完成后的临时 PDF 延迟清理（180 秒后删除，避免系统打印面板尚未完成时提前删文件）。
    public static func scheduleTemporaryCleanup(_ url: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 「另存为 PDF」：不弹打印机对话框，直接把按配置排版后的结果写到指定文件。
    @discardableResult
    public static func saveAsPDF(config: PrintConfig, to outputURL: URL, password: String? = nil, url explicitURL: URL? = nil) -> Bool {
        guard let url = explicitURL ?? Console.shared.currentDocumentURL else { return false }
        do {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("gerbee-saveprint-\(UUID().uuidString).pdf")
            _ = try PrintPreparation.preparePDF(url: url, config: config, outputURL: tmp, password: password)
            try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            try FileManager.default.moveItem(at: tmp, to: outputURL)
            return true
        } catch {
            return false
        }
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

extension PrintConfig {
    /// 默认「直接打印当前文档」配置：整本、适应纸张、原始纸张尺寸、无额外边距、1 份。
    var isDefaultForDirectPrint: Bool {
        pageRange == .all && scaling == .fitPage && paper == .original && orientation == .auto
            && margins == .zero && copies == 1
    }
}

/// 对 PDFExtrasKit 的薄封装（本文件只依赖 Foundation/PDFKit，避免把打印逻辑与面板耦合）。
public enum PDFExtrasKitPageBridge {
    public typealias NUpOptions = PageLayoutService.NUpOptions

    public static func nUp(url: URL, options: NUpOptions, outputURL: URL, password: String? = nil) throws {
        try PageLayoutService.nUp(url: url, options: options, outputURL: outputURL, password: password)
    }
}
