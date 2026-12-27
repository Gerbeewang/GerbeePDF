// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

/// Finder 扩展与主 App 之间的通信协议常量。
/// - 扩展运行在沙盒中，使用 App Group 容器中的共享目录传递“待处理请求”（文件路径列表）。
/// - 扩展无法把任意路径文件直接交给主 App（沙盒限制），主 App 收到请求后自行读取路径。
/// - 结果通知通过 App Group 内的 JSON 文件 + DistributedNotificationCenter 双通道，尽力而为。
public enum GerbeeShared {
    public static let appGroup = "group.com.gerbee.GerbeePDF"
    public static let distributedNotification = Notification.Name("com.gerbee.GerbeePDF.distributed")
    /// 沙盒容器外可写的兜底路径（仅非 App Store 签名包使用；未启用 App Group 时靠它传递请求）。
    public static let fallbackRequestsPath = NSHomeDirectory() + "/Library/Application Support/GerbeePDF/Requests"

    /// 扩展请求动作。
    public struct Request: Codable, Sendable, Equatable {
        public enum Action: String, Codable, Sendable {
            case open          // 用 GerbeePDF 打开
            case quickMerge    // 快速合并为 PDF
            case compress      // 压缩 PDF
            case exportImages  // 导出为图片
            case renameBatch   // 按内容批量重命名
        }
        public var id: String
        public var action: Action
        public var urls: [String]
        public var createdAt: Date

        public init(id: String = UUID().uuidString, action: Action, urls: [String], createdAt: Date = Date()) {
            self.id = id
            self.action = action
            self.urls = urls
            self.createdAt = createdAt
        }
    }

    /// 所有候选请求目录（App Group 容器优先，其次用户 Library 兜底目录）。
    public static func candidateDirectories() -> [URL] {
        var dirs: [URL] = []
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            dirs.append(groupURL.appendingPathComponent("Requests", isDirectory: true))
        }
        dirs.append(URL(fileURLWithPath: fallbackRequestsPath))
        for d in dirs { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return dirs
    }

    /// 兼容旧调用：主共享目录。
    public static func sharedDirectory() -> URL? {
        candidateDirectories().first
    }

    /// 写入一个请求（原子写，尽力写入每个可写目录）。
    @discardableResult
    public static func writeRequest(_ request: Request) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(request) else { return false }
        var any = false
        for dir in candidateDirectories() {
            let url = dir.appendingPathComponent("\(request.id).json")
            if (try? data.write(to: url, options: .atomic)) != nil { any = true }
        }
        return any
    }

    /// 删除指定 id 的待处理请求文件（用于 URL Scheme 通道到达后清理同 ID 的 JSON，避免重复执行）。
    public static func removeRequest(id: String) {
        let fm = FileManager.default
        for dir in candidateDirectories() {
            let url = dir.appendingPathComponent("\(id).json")
            try? fm.removeItem(at: url)
        }
    }

    // MARK: - URL Scheme 通道（沙盒扩展跨进程唤起主 App 最可靠的方式）
    public enum URLScheme {
        public static let scheme = "gerbeepdf"

        public static func makeURL(action: Request.Action, paths: [String], id: String = UUID().uuidString) -> URL? {
            guard let data = try? JSONSerialization.data(withJSONObject: paths) else { return nil }
            let b64 = data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            var comps = URLComponents()
            comps.scheme = scheme
            comps.host = action.rawValue
            comps.queryItems = [
                URLQueryItem(name: "paths", value: b64),
                URLQueryItem(name: "id", value: id),
            ]
            return comps.url
        }

        public static func parse(_ url: URL) -> (action: Request.Action, paths: [String])? {
            guard let parsed = parseWithID(url) else { return nil }
            return (parsed.action, parsed.paths)
        }

        public static func parseWithID(_ url: URL) -> (action: Request.Action, paths: [String], id: String?)? {
            guard url.scheme?.lowercased() == scheme, let host = url.host,
                  let action = Request.Action(rawValue: host) else { return nil }
            guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let raw = comps.queryItems?.first(where: { $0.name == "paths" })?.value else { return nil }
            let id = comps.queryItems?.first(where: { $0.name == "id" })?.value
            var b64 = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while b64.count % 4 != 0 { b64 += "=" }
            guard let data = Data(base64Encoded: b64),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return nil }
            return (action, arr, id)
        }
    }

    /// 读取并移除所有待处理请求（按创建时间排序，多目录去重）。
    public static func drainRequests(excludingIDs excluded: Set<String> = []) -> [Request] {
        let fm = FileManager.default
        var seen = Set<String>()
        var requests: [Request] = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for dir in candidateDirectories() {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for f in files where f.pathExtension == "json" {
                if let data = try? Data(contentsOf: f), let req = try? decoder.decode(Request.self, from: data) {
                    if !excluded.contains(req.id), seen.insert(req.id).inserted { requests.append(req) }
                }
                try? fm.removeItem(at: f)
            }
        }
        return requests.sorted { $0.createdAt < $1.createdAt }
    }
}
