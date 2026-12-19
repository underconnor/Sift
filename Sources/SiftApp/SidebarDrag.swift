import SwiftUI
import UniformTypeIdentifiers

/// Only a single-use, local token goes on the pasteboard. The item itself stays in the view.
struct SidebarDrag {
    static let type = UTType(exportedAs: "kr.flyjung.sift.sidebar-item", conformingTo: .data)
    let item: SidebarItem
    let token = Data(UUID().uuidString.utf8)

    func provider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) { completion in
            completion(token, nil)
            return nil
        }
        return provider
    }
}

struct SidebarDropTarget: Equatable {
    let item: SidebarItem
    let position: SidebarDropPosition

    func guideRow(in rows: [SidebarRow]) -> SidebarItem? {
        guard position != .inside, let index = rows.firstIndex(where: { $0.id == item }) else { return nil }
        guard position == .after else { return item }
        let level = rows[index].depth
        var last = index
        while last + 1 < rows.count && rows[last + 1].depth > level { last += 1 }
        return rows[last].id
    }
}

struct SidebarDrop: DropDelegate {
    let model: WorkspaceModel
    let target: SidebarItem
    let member: Bool
    @Binding var session: SidebarDrag?
    @Binding var highlight: SidebarDropTarget?
    let apply: @MainActor (SidebarItem, SidebarDropTarget) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        guard let item = session?.item, item != target, info.hasItemsConforming(to: [SidebarDrag.type]) else { return false }
        if member, case .folder = item { return false }
        switch (item, target) {
        case (.recording(let id), .folder(let destination)):
            guard let source = model.documents.first(where: { $0.id == id }) else { return false }
            return source.categoryID != destination
        case (.recording(let id), .favorites):
            return model.documents.first(where: { $0.id == id })?.isFavorite == false
        case (.recording(let id), .root):
            return model.filter != .favorites && model.documents.first(where: { $0.id == id })?.categoryID != nil
        case (.folder, .root): return true
        case (.folder(let source), .folder(let destination)):
            return model.categoryTree.canMove(source, to: destination)
        default: return false
        }
    }

    private func destination(_ info: DropInfo) -> SidebarDropTarget? {
        guard validateDrop(info: info), let item = session?.item else { return nil }
        let position: SidebarDropPosition
        if case .folder = target { position = .at(info.location.y, dragging: item) }
        else { position = .inside }
        guard !model.targetsCurrentParent(item, on: target, position: position) else { return nil }
        return SidebarDropTarget(item: target, position: position)
    }

    func dropEntered(info: DropInfo) {
        highlight = destination(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let active = destination(info) else {
            dropExited(info: info)
            return DropProposal(operation: .forbidden)
        }
        if highlight != active { highlight = active }
        return DropProposal(operation: target == .favorites ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        if highlight?.item == target { highlight = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { highlight = nil; session = nil }
        guard let result = destination(info), let drag = session,
              let provider = info.itemProviders(for: [SidebarDrag.type]).first else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: SidebarDrag.type.identifier) { [apply] data, _ in
            guard data == drag.token else { return }
            Task { @MainActor in apply(drag.item, result) }
        }
        return true
    }
}
