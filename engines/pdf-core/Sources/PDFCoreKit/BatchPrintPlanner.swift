// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit

/// 批量打印（#31）的单个来源：一个 PDF 或一张图片。
/// `password` 仅保存在内存中（不写日志/配置），用于加密 PDF 的逐文件解锁。
public struct BatchPrintSource: Identifiable, Equatable, Sendable, Codable {
    public var id: UUID
    public var url: URL
    public var displayName: String
    public var isImage: Bool
    public var pageCount: Int
    public var fileSizeBytes: Int64
    public var password: String?
    /// 读取失败/加密未解锁等原因；非 nil 时该文件不参与打印。
    public var errorMessage: String?
    /// 该文件是否因为需要打开密码而失败（UI 据此显示密码输入入口）。
    public var needsPassword: Bool

    public init(id: UUID = UUID(), url: URL, displayName: String? = nil, isImage: Bool,
                pageCount: Int = 0, fileSizeBytes: Int64 = 0, password: String? = nil,
                errorMessage: String? = nil, needsPassword: Bool = false) {
        self.id = id
        self.url = url
        self.displayName = displayName ?? url.lastPathComponent
        self.isImage = isImage
        self.pageCount = pageCount
        self.fileSizeBytes = fileSizeBytes
        self.password = password
        self.errorMessage = errorMessage
        self.needsPassword = needsPassword
    }

    /// 是否可用（无错误且至少 1 页）。
    public var isValid: Bool { errorMessage == nil && pageCount > 0 }
}

/// 批量打印计划：有序来源列表 + 页数统计 + 合并为单一临时 PDF 的输入计划。
/// 纯逻辑层（PDFCoreKit），UI 只负责绑定与调用；与现有打印通道完全隔离。
public struct BatchPrintPlan: Equatable, Sendable {
    public var sources: [BatchPrintSource]

    public init(sources: [BatchPrintSource] = []) {
        self.sources = sources
    }

    /// 参与打印的有效来源（保持列表顺序）。
    public var validSources: [BatchPrintSource] {
        sources.filter { $0.isValid }
    }

    /// 全部有效来源的合计页数。
    public var totalPages: Int {
        validSources.reduce(0) { $0 + $1.pageCount }
    }

    /// 有效文件数。
    public var validFileCount: Int { validSources.count }

    /// 是否可以开始打印。
    public var canPrint: Bool { validFileCount > 0 && totalPages > 0 }

    /// 底部合计文案，例如「3 个文件 · 共 7 页」。
    public var summaryText: String {
        let files = validFileCount
        if files == 0 { return "尚未添加可打印的文件" }
        return "\(files) 个文件 · 共 \(totalPages) 页"
    }

    /// 系统打印任务标题，例如「批量打印：合同.pdf 等 3 个文件（共 7 页）」。
    public var jobTitle: String {
        let valid = validSources
        guard let first = valid.first else { return "批量打印" }
        if valid.count == 1 {
            return "批量打印：\(first.displayName)（共 \(totalPages) 页）"
        }
        return "批量打印：\(first.displayName) 等 \(valid.count) 个文件（共 \(totalPages) 页）"
    }

    /// 按列表顺序展开为可交给 `PDFDocumentService.compose` 的页面引用：
    /// PDF 逐页展开并携带各自的打开密码；多页 TIFF 展开全部帧，其余图片各成一页。
    public func makePageRefs() -> [PDFPageRef] {
        var refs: [PDFPageRef] = []
        for source in validSources {
            if source.isImage {
                for i in 0..<max(1, source.pageCount) {
                    refs.append(PDFPageRef(source: source.url, pageIndex: i))
                }
            } else {
                for i in 0..<source.pageCount {
                    refs.append(PDFPageRef(source: source.url, pageIndex: i, password: source.password))
                }
            }
        }
        return refs
    }

    /// 将 `index` 对应来源上移一位；返回是否发生变化。
    @discardableResult
    public mutating func moveUp(at index: Int) -> Bool {
        guard index > 0, index < sources.count else { return false }
        sources.swapAt(index, index - 1)
        return true
    }

    /// 将 `index` 对应来源下移一位；返回是否发生变化。
    @discardableResult
    public mutating func moveDown(at index: Int) -> Bool {
        guard index >= 0, index < sources.count - 1 else { return false }
        sources.swapAt(index, index + 1)
        return true
    }

    /// 移除指定范围/索引的来源。
    public mutating func remove(at indices: IndexSet) {
        for i in indices.sorted(by: >) where i >= 0 && i < sources.count {
            sources.remove(at: i)
        }
    }

    /// 清空队列。
    public mutating func removeAll() {
        sources.removeAll()
    }

    // MARK: - 临时输出

    /// 批量打印临时 PDF 固定前缀（系统临时目录，不落入用户目录）。
    public static let temporaryFilePrefix = "gerbee-batchprint-"

    /// 系统临时目录中的唯一临时 PDF 路径。
    public static func makeTemporaryOutputURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(temporaryFilePrefix)\(UUID().uuidString).pdf")
    }

    // MARK: - 文件夹收集

    /// 是否为批量打印支持的来源文件（PDF 或平台支持的图片格式）。
    public static func isSupported(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "pdf" || ImageSupport.isSupportedImage(url)
    }

    /// 展开输入（文件/文件夹）并过滤支持的 PDF/图片：
    /// - 直接传入的文件保持原有顺序（拖入顺序）；文件夹递归展开，内部按文件名自然排序（a2 在 a10 前）。
    /// - 跳过隐藏文件/包内文件、不支持的类型与不存在的路径。
    /// - 按标准化路径（小写，兼容大小写不敏感卷）去重，保留首次出现的位置。
    /// - Returns: `urls` 为有序可打印来源；`skipped` 为被跳过的文件名（用于提示）。
    public static func collect(urls: [URL], recursive: Bool = true) -> (urls: [URL], skipped: [String]) {
        let fm = FileManager.default
        var result: [URL] = []
        var skipped: [String] = []
        var seen = Set<String>()

        func dedupeKey(_ url: URL) -> String {
            url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        }

        func appendIfNeeded(_ url: URL) {
            let key = dedupeKey(url)
            guard !seen.contains(key) else { return }
            seen.insert(key)
            result.append(url.standardizedFileURL)
        }

        func enumerateFolder(_ folder: URL) -> [URL] {
            var found: [URL] = []
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .nameKey]
            let options: FileManager.DirectoryEnumerationOptions = recursive
                ? [.skipsHiddenFiles, .skipsPackageDescendants]
                : [.skipsHiddenFiles, .skipsPackageDescendants, .skipsSubdirectoryDescendants]
            guard let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: keys, options: options) else {
                return []
            }
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: Set(keys))
                if values?.isDirectory == true { continue }
                if values?.isRegularFile == false { continue }
                found.append(fileURL)
            }
            return found.sorted { naturalLess($0, $1) }
        }

        for input in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: input.path, isDirectory: &isDir) else {
                skipped.append(input.lastPathComponent)
                continue
            }
            if isDir.boolValue {
                let files = enumerateFolder(input)
                for file in files {
                    if isSupported(file) {
                        appendIfNeeded(file)
                    } else {
                        skipped.append(file.lastPathComponent)
                    }
                }
            } else if isSupported(input) {
                appendIfNeeded(input)
            } else {
                skipped.append(input.lastPathComponent)
            }
        }
        return (result, skipped)
    }

    /// 自然顺序比较（a2 在 a10 前）：先按文件名（lastPathComponent），同名时按完整路径稳定排序。
    public static func naturalLess(_ lhs: URL, _ rhs: URL) -> Bool {
        let nameOrder = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        let a = lhs.standardizedFileURL.path
        let b = rhs.standardizedFileURL.path
        let order = a.localizedStandardCompare(b)
        if order == .orderedSame { return a < b }
        return order == .orderedAscending
    }

    // MARK: - 页数/加密检查

    /// 检查单个文件，生成来源条目（不抛错；失败信息写入 `errorMessage`）。
    public static func inspectSource(url: URL, password: String? = nil) -> BatchPrintSource {
        let fm = FileManager.default
        let isImage = ImageSupport.isSupportedImage(url)
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0

        guard fm.fileExists(atPath: url.path) else {
            return BatchPrintSource(url: url, isImage: isImage, pageCount: 0, fileSizeBytes: 0,
                                    password: password, errorMessage: PDFEngineError.fileNotFound(url.lastPathComponent).localizedDescription)
        }

        if isImage {
            // 仅读图片头信息验证可解码，不整张解码；多页 TIFF 展开全部帧，其余图片为 1 页。
            let count = ImageSupport.pageCount(of: url)
            guard count > 0 else {
                return BatchPrintSource(url: url, isImage: true, pageCount: 0, fileSizeBytes: size,
                                        password: password, errorMessage: "无法读取图片：\(url.lastPathComponent)")
            }
            return BatchPrintSource(url: url, isImage: true, pageCount: count, fileSizeBytes: size, password: password)
        }

        guard url.pathExtension.lowercased() == "pdf" else {
            return BatchPrintSource(url: url, isImage: false, pageCount: 0, fileSizeBytes: size,
                                    password: password, errorMessage: "不支持的文件类型：\(url.lastPathComponent)")
        }

        do {
            let summary = try PDFDocumentService.summary(url: url, password: password)
            guard summary.pageCount > 0 else {
                return BatchPrintSource(url: url, isImage: false, pageCount: 0, fileSizeBytes: size,
                                        password: password, errorMessage: "PDF 没有可打印的页面：\(url.lastPathComponent)")
            }
            return BatchPrintSource(url: url, isImage: false, pageCount: summary.pageCount,
                                    fileSizeBytes: size, password: password)
        } catch let error as PDFEngineError {
            let needsPassword: Bool
            switch error {
            case .passwordRequired, .wrongPassword: needsPassword = true
            default: needsPassword = false
            }
            return BatchPrintSource(url: url, isImage: false, pageCount: 0, fileSizeBytes: size,
                                    password: password, errorMessage: error.localizedDescription,
                                    needsPassword: needsPassword)
        } catch {
            return BatchPrintSource(url: url, isImage: false, pageCount: 0, fileSizeBytes: size,
                                    password: password, errorMessage: "无法打开 PDF：\(url.lastPathComponent)")
        }
    }

    /// 检查一批来源（保持传入顺序），生成批量打印计划。
    public static func inspect(urls: [URL], password: (URL) -> String? = { _ in nil }) -> BatchPrintPlan {
        BatchPrintPlan(sources: urls.map { inspectSource(url: $0, password: password($0)) })
    }
}
