// SPDX-License-Identifier: MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFCoreKit
import PDFConvertKit
import UniformTypeIdentifiers

/// #17 侧边栏书签树：展开/折叠、搜索过滤、点击跳转、拖拽排序、改名、改目标页。
struct BookmarkTreeView: View {
    @EnvironmentObject var state: AppState
    @State private var tree: [BookmarkItem] = []
    @State private var searchText = ""
    @State private var editingID: UUID?
    @State private var editingTitle = ""
    @State private var editingPage: String = ""
    @State private var expanded: Set<UUID> = []
    @State private var savedMessage = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                TextField("搜索书签", text: $searchText).textFieldStyle(.plain).font(.caption)
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).font(.caption)
                Button { writeBack() } label: { Image(systemName: "square.and.arrow.down") }.buttonStyle(.borderless).font(.caption)
                    .help("把当前书签树写入文档（无损回填批注/表单）")
            }.padding(.horizontal, 8).padding(.vertical, 5)
            Divider()
            if tree.isEmpty {
                Text("当前文档没有书签").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(tree) { item in
                            row(item, depth: 0)
                        }
                    }.padding(.vertical, 4)
                }
            }
            if !savedMessage.isEmpty {
                Text(savedMessage).font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 4)
            }
        }
        .onAppear { reload() }
        .onChange(of: state.documentURL) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .gerbeeBookmarksChanged)) { _ in reload() }
    }

    private func reload() {
        guard let doc = state.document else { tree = []; return }
        tree = DocumentEnhancement.readBookmarks(from: doc)
        // 默认全部展开首层根书签（循环外判断 cleared）
        var firstLoad = true
        for b in tree {
            if expanded.isEmpty && firstLoad { expanded.insert(b.id) }
            firstLoad = false
            if expanded.isEmpty { expanded.insert(b.id) }
        }
        // 修正：清除折叠残留后，展开所有根节点
        for b in tree { expanded.insert(b.id) }
    }

    private func row(_ item: BookmarkItem, depth: Int) -> AnyView {
        let visible = searchText.isEmpty || matches(item)
        var content: [AnyView] = []
        if visible {
            content.append(AnyView(HStack(spacing: 4) {
                Spacer().frame(width: CGFloat(depth) * 12)
                if !item.children.isEmpty {
                    Button {
                        if expanded.contains(item.id) { expanded.remove(item.id) } else { expanded.insert(item.id) }
                    } label: {
                        Image(systemName: expanded.contains(item.id) ? "chevron.down" : "chevron.right").font(.caption2)
                    }.buttonStyle(.borderless)
                } else {
                    Image(systemName: "bookmark").font(.caption2).foregroundStyle(.secondary)
                }
                if editingID == item.id {
                    TextField("标题", text: $editingTitle).textFieldStyle(.roundedBorder).font(.caption)
                        .onSubmit { commitEdit(item) }
                    TextField("页", text: $editingPage).textFieldStyle(.roundedBorder).font(.caption2).frame(width: 34)
                        .onSubmit { commitEdit(item) }
                    Button("✓") { commitEdit(item) }.buttonStyle(.borderless).font(.caption)
                } else {
                    Text(item.title).font(.caption).lineLimit(1)
                    Spacer()
                    Text("第 \(item.pageIndex + 1) 页").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                editingID = item.id
                editingTitle = item.title
                editingPage = "\(item.pageIndex + 1)"
            }
            .onTapGesture(count: 1) {
                state.isSelectionMode = false
                state.currentPageIndex = item.pageIndex
                NotificationCenter.default.post(name: .gerbeeJumpToPage, object: item.pageIndex)
            }
            .contextMenu {
                Button("重命名/改页") { editingID = item.id; editingTitle = item.title; editingPage = "\(item.pageIndex + 1)" }
                Button("上移") { move(item.id, up: true) }
                Button("下移") { move(item.id, up: false) }
                Button("删除", role: .destructive) { deleteItem(item.id) }
            }
            .onDrag {
                NSItemProvider(object: item.id.uuidString as NSString)
            }
            .onDrop(of: [UTType.text], delegate: BookmarkDropDelegate(targetID: item.id, tree: $tree))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Color.accentColor.opacity(state.currentPageIndex == item.pageIndex ? 0.10 : 0))))
        }
        if !searchText.isEmpty || expanded.contains(item.id) {
            for child in item.children {
                content.append(row(child, depth: depth + 1))
            }
        }
        return AnyView(VStack(alignment: .leading, spacing: 1) { ForEach(0..<content.count, id: \.self) { content[$0] } })
    }

    private func matches(_ item: BookmarkItem) -> Bool {
        if item.title.localizedCaseInsensitiveContains(searchText) { return true }
        return item.children.contains { matches($0) }
    }

    private func commitEdit(_ item: BookmarkItem) {
        var updated = tree
        func walk(_ list: inout [BookmarkItem]) -> Bool {
            for i in list.indices {
                if list[i].id == item.id {
                    list[i].title = editingTitle
                    if let p = Int(editingPage) { list[i].pageIndex = max(0, p - 1) }
                    return true
                }
                if walk(&list[i].children) { return true }
            }
            return false
        }
        if walk(&updated) { tree = updated }
        editingID = nil
    }

    /// 同级上移/下移书签（递归查找所在层级并交换相邻位置）。
    private func move(_ id: UUID, up: Bool) {
        func walk(_ list: inout [BookmarkItem]) -> Bool {
            if let idx = list.firstIndex(where: { $0.id == id }) {
                let target = up ? idx - 1 : idx + 1
                guard target >= 0, target < list.count else { return true }
                list.swapAt(idx, target)
                return true
            }
            for i in list.indices { if walk(&list[i].children) { return true } }
            return false
        }
        var updated = tree
        if walk(&updated) { tree = updated }
    }

    private func deleteItem(_ id: UUID) {
        func remove(_ list: inout [BookmarkItem]) -> Bool {
            if let idx = list.firstIndex(where: { $0.id == id }) { list.remove(at: idx); return true }
            for i in list.indices { if remove(&list[i].children) { return true } }
            return false
        }
        var updated = tree
        if remove(&updated) { tree = updated }
    }

    private func writeBack() {
        guard let url = state.documentURL else { return }
        let bms = tree
        let out = state.makeWorkingSnapshotURL(prefix: "bookmarktree")
        let pw = state.currentPassword
        state.runTask("正在写入书签…", onSuccess: { _ in
            Task { @MainActor in
                state.openEditedResult(url: out, password: pw, actionName: "侧边栏书签写入",
                                       keepingPage: state.currentPageIndex, keepSaveTarget: true, markUnsaved: true)
                savedMessage = "已写入书签（可撤销保存）"
                NotificationCenter.default.post(name: .gerbeeBookmarksChanged, object: nil)
            }
        }) { progress in
            let r = try BookmarkService.writeLossless(bms, to: url, outputURL: out, password: pw)
            progress(1)
            return "书签已写入（\(r.bookmarkCount) 条，保留批注 \(r.preservedAnnotationCount)）"
        }
    }
}

struct BookmarkDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var tree: [BookmarkItem]
    func performDrop(info: DropInfo) -> Bool {
        guard let provider = info.itemProviders(for: [UTType.text]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { obj, _ in
            guard let str = obj as? String, let srcID = UUID(uuidString: str), srcID != targetID else { return }
            DispatchQueue.main.async {
                // 书签树纯逻辑：拖拽到自身/子孙节点时拒绝，避免先摘除父节点导致整棵子树丢失
                guard let moved = BookmarkTreeOps.moveNode(in: tree, sourceID: srcID, targetID: targetID) else { return }
                tree = moved
            }
        }
        return true
    }
}

/// 书签树纯逻辑操作（便于单元测试）：拖拽移动、同级调序、安全校验。
public enum BookmarkTreeOps {
    /// 判断 nodeID 是否位于 root 的子树内（含自身）。
    public static func contains(_ root: BookmarkItem, id nodeID: UUID) -> Bool {
        if root.id == nodeID { return true }
        return root.children.contains { contains($0, id: nodeID) }
    }

    private static func find(_ list: [BookmarkItem], id: UUID) -> BookmarkItem? {
        for item in list {
            if item.id == id { return item }
            if let f = find(item.children, id: id) { return f }
        }
        return nil
    }

    private static func remove(_ list: inout [BookmarkItem], id: UUID) -> BookmarkItem? {
        if let idx = list.firstIndex(where: { $0.id == id }) {
            return list.remove(at: idx)
        }
        for i in list.indices {
            if let removed = remove(&list[i].children, id: id) { return removed }
        }
        return nil
    }

    private static func insertAfter(_ list: inout [BookmarkItem], targetID: UUID, node: BookmarkItem) -> Bool {
        if let idx = list.firstIndex(where: { $0.id == targetID }) {
            list.insert(node, at: min(list.count, idx + 1)); return true
        }
        for i in list.indices {
            if insertAfter(&list[i].children, targetID: targetID, node: node) { return true }
        }
        return false
    }

    /// 把 sourceID 节点移动到 targetID 之后（目标在同一层级或其它分支）。
    /// 若 targetID 位于 source 子树内（含自身），返回 nil 拒绝操作，保证树不丢失。
    public static func moveNode(in tree: [BookmarkItem], sourceID: UUID, targetID: UUID) -> [BookmarkItem]? {
        guard sourceID != targetID, let source = find(tree, id: sourceID) else { return nil }
        if contains(source, id: targetID) { return nil }
        var updated = tree
        guard let removed = remove(&updated, id: sourceID) else { return nil }
        guard insertAfter(&updated, targetID: targetID, node: removed) else { return tree }
        return updated
    }
}
