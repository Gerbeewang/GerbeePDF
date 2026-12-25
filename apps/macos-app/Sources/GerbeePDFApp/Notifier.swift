// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit

/// 通知辅助（主 App 侧）。
enum Notifier {
    static func post(title: String, body: String) {
        // 主 App 使用 UserNotifications 需要授权；为降低打扰，实际由 UI toast 承担反馈，
        // 这里只是占位（后续可申请授权后启用系统通知）。
        _ = title
        _ = body
    }
}
