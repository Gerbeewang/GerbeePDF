// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

/// CLI 参数解析：按子命令隔离布尔开关与带值选项，避免同名选项（如 --json / --marks）跨命令互相吞并。
/// 同时兼容旧式 `--switch=1` / `--switch 1` 布尔写法，不再把值误塞入位置参数。
public enum CLIArgumentParser {
    public struct Parsed: Equatable, Sendable {
        public var positionals: [String]
        public var flags: [String: String]
        public var switches: Set<String>

        public init(positionals: [String] = [], flags: [String: String] = [:], switches: Set<String> = []) {
            self.positionals = positionals
            self.flags = flags
            self.switches = switches
        }
    }

    /// 各子命令通用的布尔开关（永不消耗下一个参数）。
    public static let commonBooleanSwitches: Set<String> = [
        "remove-bg", "no-dedup", "no-scale", "landscape", "portrait",
        "no-border", "page-numbers", "border", "vertical", "transparent", "grayscale", "help",
        "no-rotate", "silent", "print", "no-keep-orientation", "no-denoise", "ocr", "skip-unused",
        "no-alpha", "list", "original", "fold", "diagnose-only", "allow-permission-bypass", "deskew",
        "libreoffice", "retry", "dry-run", "apply", "undo", "force", "no-ocr", "flip-back", "split",
        "no-trim", "no-summary", "no-label", "from-toc", "from-headings", "lossless", "strict-below",
        "keep-text", "images", "no-page-comments", "overwrite", "no-merge-pages", "sheet-per-table",
        "no-verify", "continue-on-error", "recursive", "bake-forms", "keep-links", "keep-bookmarks",
        "keep-metadata", "keep-vector", "background-only", "flatten", "invert", "stop-on-error",
    ]

    /// 子命令专属布尔开关（同名选项在其他命令里可能是带值参数，例如 compare/invoice-pack 的 --json、
    /// bleed 的 --marks）。
    private static let perCommandBooleanSwitches: [String: Set<String>] = [
        "ask": ["json"],
        "nup": ["marks"],
        "booklet": ["marks"],
    ]

    public static func booleanSwitches(for command: String) -> Set<String> {
        commonBooleanSwitches.union(perCommandBooleanSwitches[command.lowercased()] ?? [])
    }

    private static func isTruthy(_ value: String) -> Bool {
        switch value.lowercased() {
        case "1", "true", "yes", "on": return true
        default: return false
        }
    }

    private static func isFalsy(_ value: String) -> Bool {
        switch value.lowercased() {
        case "0", "false", "no", "off": return true
        default: return false
        }
    }

    private static func optionKey(_ token: String) -> String? {
        guard token.hasPrefix("--") else { return nil }
        let body = token.dropFirst(2)
        guard !body.isEmpty else { return nil }
        return String(body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0])
    }

    public static func parse(command: String, args: [String]) -> Parsed {
        let boolSwitches = booleanSwitches(for: command)
        var positionals: [String] = []
        var flags: [String: String] = [:]
        var switches = Set<String>()
        var i = 0
        while i < args.count {
            let a = args[i]
            if a.hasPrefix("--"), a.count > 2 {
                let body = String(a.dropFirst(2))
                let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = String(parts[0])
                let inlineValue: String? = parts.count > 1 ? String(parts[1]) : nil
                if boolSwitches.contains(key) {
                    if let inlineValue {
                        // 旧式 `--switch=1|true` 显式开启；`=0|false` 显式关闭
                        if isFalsy(inlineValue) {
                            i += 1
                        } else {
                            switches.insert(key)
                            i += 1
                        }
                        continue
                    }
                    // 兼容旧的 `--switch 1` / `--switch 0` 写法，避免值落入位置参数
                    if i + 1 < args.count, isTruthy(args[i + 1]) || isFalsy(args[i + 1]) {
                        if isTruthy(args[i + 1]) { switches.insert(key) }
                        i += 2
                        continue
                    }
                    switches.insert(key)
                    i += 1
                    continue
                }
                // 带值选项
                if let inlineValue {
                    flags[key] = inlineValue
                    i += 1
                    continue
                }
                if i + 1 < args.count {
                    let next = args[i + 1]
                    let nextIsKnownSwitch = optionKey(next).map { boolSwitches.contains($0) } ?? false
                    if !nextIsKnownSwitch {
                        flags[key] = next
                        i += 2
                        continue
                    }
                }
                switches.insert(key)
                i += 1
            } else {
                positionals.append(a)
                i += 1
            }
        }
        return Parsed(positionals: positionals, flags: flags, switches: switches)
    }
}
