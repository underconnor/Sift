import Foundation
import SiftCore

enum SidebarItem: Hashable, Sendable {
    case root, favorites, folder(UUID?), recording(UUID)
}

struct SidebarRow: Identifiable {
    let id: SidebarItem
    let depth: Int
    let count: Int
    let folder: RecordingCategory?
    let document: RecordingDocument?
    let memberDropTarget: SidebarItem?

    init(folder: RecordingCategory?, depth: Int, count: Int) {
        id = .folder(folder?.id)
        self.folder = folder
        document = nil
        memberDropTarget = nil
        self.depth = depth
        self.count = count
    }

    init(_ recording: RecordingDocument, depth: Int, parent: UUID? = nil) {
        id = .recording(recording.id)
        // A flat list (especially Favorites) has no visible destination folder.
        memberDropTarget = depth > 0 ? .folder(parent) : nil
        document = recording
        folder = nil
        self.depth = depth
        count = 0
    }
}

enum SidebarDropPosition: Equatable {
    case before, inside, after
    static let rowHeight: CGFloat = 34

    static func at(_ y: CGFloat, dragging item: SidebarItem) -> Self {
        guard case .folder = item else { return .inside }
        if y < 8 { return .before }
        if y > rowHeight - 8 { return .after }
        return .inside
    }
}

@MainActor
extension WorkspaceModel {
    /// Both arrow-key navigation and the rendered list consume the same visible order.
    func sidebarRows(collapsed: Set<UUID?>) -> [SidebarRow] {
        // Pointer movement, focus, and recorder ticks must not rescan the transcripts.
        if let cached = sidebarCache, cached.collapsed == collapsed { return cached.rows }
        let rows = buildSidebarRows(collapsed: collapsed)
        if filter != .recent { sidebarCache = (collapsed, rows) }
        return rows
    }

    private func buildSidebarRows(collapsed: Set<UUID?>) -> [SidebarRow] {
        let visible = visibleDocuments
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let tree = categoryTree
        if tree.ordered.isEmpty || filter == .favorites { return visible.map { SidebarRow($0, depth: 0) } }
        let valid = Set(tree.ordered.map(\.id))
        let grouped = Dictionary(grouping: visible) { doc in doc.categoryID.flatMap { valid.contains($0) ? $0 : nil } }
        var counts = grouped.mapValues(\.count)
        var show = query.isEmpty ? valid : tree.matchingFolders(query)
        for node in tree.ordered.reversed() {
            let count = counts[node.id, default: 0]
            if count > 0 { show.insert(node.id) }
            if let parent = node.parentID {
                counts[parent, default: 0] += count
                if show.contains(node.id) { show.insert(parent) }
            }
        }
        var rows: [SidebarRow] = []
        var stack: [(RecordingCategory, Int, Bool)] = tree.children(of: nil).reversed().map { ($0, 0, false) }
        while let (node, level, visitedChildren) = stack.popLast() {
            guard show.contains(node.id) else { continue }
            if visitedChildren {
                for doc in grouped[node.id] ?? [] { rows.append(SidebarRow(doc, depth: level + 1, parent: node.id)) }
            } else {
                rows.append(SidebarRow(folder: node, depth: level, count: counts[node.id] ?? 0))
                if query.isEmpty && collapsed.contains(node.id) { continue }
                stack.append((node, level, true))
                for child in tree.children(of: node.id).reversed() { stack.append((child, level + 1, false)) }
            }
        }
        let unfiled = grouped[nil] ?? []
        if !unfiled.isEmpty || query.isEmpty {
            rows.append(SidebarRow(folder: nil, depth: 0, count: unfiled.count))
            if !query.isEmpty || !collapsed.contains(nil) {
                rows += unfiled.map { SidebarRow($0, depth: 1) }
            }
        }
        return rows
    }

    @discardableResult
    func applyDrop(_ item: SidebarItem, on target: SidebarItem, position: SidebarDropPosition) -> Bool {
        guard !targetsCurrentParent(item, on: target, position: position) else { return false }
        switch (item, target) {
        case (.recording(let id), .favorites):
            return setFavorite(id, true)
        case (.recording(let id), .folder(let parent)):
            return moveRecording(id, to: parent)
        case (.folder(let id?), .root):
            return moveCategory(id, to: nil)
        case (.folder(let id?), .folder(let other?)):
            guard id != other, let folder = categories.first(where: { $0.id == other }) else { return false }
            switch position {
            case .inside: return moveCategory(id, to: other)
            case .before: return moveCategory(id, to: folder.parentID, before: other)
            case .after:
                let siblings = categoryTree.children(of: folder.parentID)
                guard let index = siblings.firstIndex(where: { $0.id == other }) else { return false }
                return moveCategory(id, to: folder.parentID, before: siblings.dropFirst(index + 1).first?.id)
            }
        default: return false
        }
    }

    func targetsCurrentParent(_ item: SidebarItem, on target: SidebarItem, position: SidebarDropPosition) -> Bool {
        guard position == .inside, case .folder(let source?) = item else { return false }
        let parent: UUID?
        switch target {
        case .root: parent = nil
        case .folder(let id?): parent = id
        default: return false
        }
        return categoryTree.children(of: parent).contains { $0.id == source }
    }
}
