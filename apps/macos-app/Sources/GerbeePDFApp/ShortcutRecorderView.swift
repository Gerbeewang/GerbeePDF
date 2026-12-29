// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import PDFCoreKit

/// 全局录制状态：录制期间快捷键中心不拦截按键并暂停老板键（M-07）。
@MainActor
final class ShortcutRecorderState {
    static let shared = ShortcutRecorderState()
    /// 是否有任意录制控件正在捕获按键。
    private(set) var isRecording = false
    /// 当前正在录制的控件 ID（避免多个录制控件同时录制）。
    private(set) var activeToken: UUID?
    /// 被其他录制控件抢占或强制结束时通知前一个控件清理 NSEvent monitor。
    private var onInterrupted: (() -> Void)?

    func begin(_ token: UUID, onInterrupted: @escaping () -> Void) {
        if let prev = self.onInterrupted, activeToken != token {
            self.onInterrupted = nil
            prev()
        }
        let wasRecording = isRecording
        isRecording = true
        activeToken = token
        self.onInterrupted = onInterrupted
        if !wasRecording {
            ShortcutCenter.shared.pauseBossKeyForRecording()
        }
    }

    func end(_ token: UUID) {
        if activeToken == token {
            isRecording = false
            activeToken = nil
            onInterrupted = nil
            ShortcutCenter.shared.resumeBossKeyAfterRecording()
        }
    }

    /// 强制结束（设置页关闭等）。
    func forceEnd() {
        let wasRecording = isRecording
        let prev = onInterrupted
        isRecording = false
        activeToken = nil
        onInterrupted = nil
        prev?()
        if wasRecording {
            ShortcutCenter.shared.resumeBossKeyAfterRecording()
        }
    }
}

/// 用于判断点击是否落在录制控件内部（点击其他区域取消录制）。
private struct RecorderAnchorView: NSViewRepresentable {
    let onView: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { onView(v) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onView(nsView) }
    }
}

/// 快捷键录制控件（macOS）：
/// - 点击进入录制态，按下 ⌘/⌃/⌥/⇧ + 键 捕获组合；
/// - Esc 取消录制；⌫（Backspace / Delete）清除绑定；
/// - 过滤单独修饰键；非法组合 / 系统保留键原地给出红色提示；
/// - 显示格式使用 ⌘⌃⌥⇧ 符号。
struct ShortcutRecorderButton: View {
    let chord: CommandShortcut?
    var placeholder: String = "未设置"
    /// 返回本次录制结果（父视图负责冲突提示与落盘）；返回 nil 表示清除。
    let onCommit: (CommandShortcut?) -> ShortcutMutationResult

    @State private var isRecording = false
    @State private var message: String?
    @State private var keyMonitor: Any?
    @State private var mouseMonitor: Any?
    @State private var token = UUID()
    @State private var anchorView: NSView?

    private var hasChord: Bool { chord != nil }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                isRecording ? stopRecording() : startRecording()
            } label: {
                Text(isRecording ? "请按下快捷键…" : (chord?.displayString ?? placeholder))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(isRecording ? Color.accentColor : (hasChord ? Color.primary : Color.secondary))
                    .frame(minWidth: 104, alignment: .center)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .background(RecorderAnchorView { view in anchorView = view })
            .help(isRecording ? "按下新的快捷键组合；Esc 取消，⌫ 清除" : "点击后按下新的快捷键组合")

            if hasChord && !isRecording {
                Button {
                    _ = onCommit(nil)
                    message = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("清除该快捷键")
            }

            if isRecording {
                Text("Esc 取消 · ⌫ 清除")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { stopRecording() }
    }

    // MARK: 录制生命周期

    private func startRecording() {
        guard !isRecording else { return }
        message = nil
        isRecording = true
        let myToken = UUID()
        token = myToken
        ShortcutRecorderState.shared.begin(myToken) {
            stopRecording(forceLocalOnly: true)
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard ShortcutRecorderState.shared.activeToken == myToken else { return event }
                return handleKeyDown(event, myToken: myToken)
            }
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated {
                guard ShortcutRecorderState.shared.activeToken == myToken else { return event }
                if let anchor = anchorView, let window = anchor.window, event.window === window {
                    let point = anchor.convert(event.locationInWindow, from: nil)
                    if anchor.bounds.contains(point) { return event }
                }
                stopRecording(myToken: myToken)
                return event
            }
        }
    }

    private func stopRecording(myToken: UUID? = nil, forceLocalOnly: Bool = false) {
        if !forceLocalOnly {
            if let myToken, ShortcutRecorderState.shared.activeToken != myToken { return }
            if isRecording || ShortcutRecorderState.shared.activeToken == token {
                ShortcutRecorderState.shared.end(token)
            }
        }
        isRecording = false
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
    }

    /// 返回 nil 表示消费按键，返回 event 表示继续传递。
    private func handleKeyDown(_ event: NSEvent, myToken: UUID) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode
        let isReturnOrEnter = event.keyCode == 0x24 || event.keyCode == 0x4C
        _ = isReturnOrEnter

        // Esc 取消录制（不保存，同时清掉之前的校验错误提示）
        if keyCode == 0x35 && flags.intersection([.command, .control, .option]).isEmpty {
            message = nil
            stopRecording(myToken: myToken)
            return nil
        }
        // Backspace / ForwardDelete 清除绑定
        if (keyCode == 0x33 || keyCode == 0x75) && flags.intersection([.command, .control, .option]).isEmpty {
            let result = onCommit(nil)
            stopRecording(myToken: myToken)
            if case .invalid(let reason) = result { message = reason }
            return nil
        }
        // 单独修饰键 / CapsLock / Fn：继续等待用户按下主键
        if CommandShortcut.modifierKeyCodes.contains(keyCode) {
            return nil
        }

        var mods: ShortcutModifiers = []
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.control) { mods.insert(.control) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.shift) { mods.insert(.shift) }

        guard let chord = CommandShortcut(keyCode: keyCode, modifiers: mods) else {
            // 未收录的键码：提示不支持，继续录制
            message = "暂不支持该按键，请换一个组合"
            return nil
        }
        if let error = chord.validationError() {
            message = error
            return nil
        }
        // 捕获成功
        let result = onCommit(chord)
        switch result {
        case .success:
            message = nil
            stopRecording(myToken: myToken)
        case .invalid(let reason):
            message = reason
            // 保持录制态，方便用户直接重按
        case .conflict:
            // 冲突由父视图弹确认框；结束本次录制
            stopRecording(myToken: myToken)
        }
        return nil
    }
}
