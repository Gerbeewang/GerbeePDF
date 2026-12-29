// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit

/// 设置 → 「快捷键」Tab：
/// - 顶部：老板键「隐藏/显示窗口」（全局热键）录制区；
/// - 列表：按分类展示 CommandRegistry 全部动作（含「更多」面板 38 项与未来新增动作）；
/// - 每项支持录制 / 清除、冲突检测与「替换」确认、系统保留键拒绝。
struct ShortcutSettingsView: View {
    @ObservedObject private var center = ShortcutCenter.shared
    @State private var searchText = ""
    @State private var pendingConflict: PendingConflict?
    @State private var banner: Banner?
    @State private var showResetConfirm = false

    private struct PendingConflict: Identifiable {
        let id = UUID()
        let chord: CommandShortcut
        let target: Target
        let existingTitle: String

        enum Target: Hashable {
            case action(CommandID)
            case bossKey
        }
    }

    private struct Banner: Identifiable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            bossKeySection
            Divider()
            controlsRow
            if let banner {
                Text(banner.text)
                    .font(.caption)
                    .foregroundStyle(banner.isError ? Color.red : Color.secondary)
                    .padding(.horizontal, 2)
            }
            actionList
        }
        .padding(14)
        .frame(minWidth: 520, minHeight: 420, maxHeight: .infinity)
        .onDisappear { ShortcutRecorderState.shared.forceEnd() }
        .alert("快捷键冲突", isPresented: Binding(get: { pendingConflict != nil }, set: { if !$0 { pendingConflict = nil } })) {
            Button("替换") { confirmReplace() }
            Button("取消", role: .cancel) { pendingConflict = nil }
        } message: {
            if let p = pendingConflict {
                Text("「\(p.chord.displayString)」已分配给『\(p.existingTitle)』。\n是否取消对方的绑定并替换为当前动作？")
            }
        }
        .confirmationDialog("恢复推荐键位？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("恢复推荐键位（覆盖当前动作绑定）") { center.applyRecommendedBindings() }
            Button("恢复推荐键位（仅补充未设置的项）") { applyRecommendedFillingEmpty() }
            Button("清空全部快捷键（用于彻底自定义）") { center.resetAll() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会写入常规推荐键位（如 ⌘O / ⌘S / ⌘Z / ⌘P 等），老板键不会被预设。")
        }
    }

    // MARK: 老板键区

    private var bossKeySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "eye.slash")
                    .foregroundStyle(.orange)
                Text("隐藏/显示窗口（老板键）").font(.headline)
                Spacer()
                Text("全局热键 · 任意应用中按一下隐藏、再按一下显示")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                ShortcutRecorderButton(chord: center.store.bossKey, placeholder: "未设置（推荐 ⌃⌥H）") { chord in
                    commit(chord, to: .bossKey)
                }
                if let activeBossKey = center.store.bossKey, center.bossKeyStatusMessage == nil {
                    Text("当前生效：\(activeBossKey.displayString)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let status = center.bossKeyStatusMessage {
                Text(status).font(.caption).foregroundStyle(.red)
            }
            Text("隐藏后再次按老板键即可恢复窗口；也可点击 Dock 图标恢复。老板键不随「恢复推荐键位」预设。")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    // MARK: 顶部操作行

    private var controlsRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索功能名称…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
            Spacer()
            Button("恢复推荐键位…") { showResetConfirm = true }
                .controlSize(.small)
                .help("写回 ⌘O / ⌘S / ⌘Z / ⌘P / ⇧⌘P 等当前平台通用快捷键预设")
            Button("清空全部") {
                center.resetAll()
                banner = Banner(text: "已清空全部快捷键与老板键。", isError: false)
            }
            .controlSize(.small)
        }
    }

    // MARK: 按分类动作列表

    private var actionList: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let groups = CommandRegistry.groupedByCategory.compactMap { group -> (String, [CommandDefinition])? in
            let defs = group.definitions.filter { def in
                query.isEmpty
                    || def.title.lowercased().contains(query)
                    || def.detail.lowercased().contains(query)
                    || def.id.rawValue.lowercased().contains(query)
                    || (center.displayString(for: def.id)?.lowercased().contains(query) ?? false)
            }
            return defs.isEmpty ? nil : (group.category, defs)
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if groups.isEmpty {
                    Text("没有匹配的功能").font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.top, 24)
                }
                ForEach(groups, id: \.0) { category, defs in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(category).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text("\(defs.count) 项").font(.caption2).foregroundStyle(.tertiary)
                        }
                        ForEach(defs) { def in
                            ShortcutRow(def: def, current: center.store.binding(for: def.id)) { newChord in
                                commit(newChord, to: .action(def.id))
                            }
                        }
                    }
                }
            }
            .padding(.trailing, 6)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: 提交 / 冲突 / 推荐键位

    private func commit(_ chord: CommandShortcut?, to target: PendingConflict.Target) -> ShortcutMutationResult {
        switch target {
        case .bossKey:
            guard let chord else {
                center.clearBossKey()
                banner = nil
                return .success
            }
            let result = center.setBossKey(chord)
            switch result {
            case .success:
                banner = nil
            case .conflict(let existingID, let title):
                let displayTitle = existingID.map { CommandRegistry.title(for: $0) } ?? title
                pendingConflict = PendingConflict(chord: chord, target: target, existingTitle: displayTitle)
            case .invalid(let reason):
                banner = Banner(text: reason, isError: true)
            }
            return result

        case .action(let id):
            guard let chord else {
                center.clearBinding(for: id)
                banner = nil
                return .success
            }
            let result = center.setBinding(chord, for: id)
            switch result {
            case .success:
                banner = nil
            case .conflict(let existingID, let title):
                pendingConflict = PendingConflict(chord: chord, target: target, existingTitle: title)
                _ = existingID
            case .invalid(let reason):
                banner = Banner(text: reason, isError: true)
            }
            return result
        }
    }

    private func confirmReplace() {
        guard let pending = pendingConflict else { return }
        pendingConflict = nil
        switch pending.target {
        case .bossKey:
            center.setBossKey(pending.chord, replaceConflicts: true)
        case .action(let id):
            center.setBinding(pending.chord, for: id, replaceConflicts: true)
        }
        banner = nil
    }

    private func applyRecommendedFillingEmpty() {
        // 仅补充尚未绑定（且不与老板键冲突）的推荐项
        let bossCanonical = center.store.bossKey?.canonicalID
        for (id, chord) in CommandShortcutStore.recommendedBindings {
            guard center.store.binding(for: id) == nil else { continue }
            guard chord.canonicalID != bossCanonical else { continue }
            center.setBinding(chord, for: id)
        }
    }
}

/// 单行动作：功能名 + 说明 + 当前绑定 + 录制/清除。
private struct ShortcutRow: View {
    let def: CommandDefinition
    let current: CommandShortcut?
    let onCommit: (CommandShortcut?) -> ShortcutMutationResult

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(def.title).font(.callout)
                    if def.requiresDocument {
                        Image(systemName: "doc.text")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .help("需要先打开文档")
                    }
                }
                Text(def.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            ShortcutRecorderButton(chord: current, onCommit: onCommit)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        )
    }
}
