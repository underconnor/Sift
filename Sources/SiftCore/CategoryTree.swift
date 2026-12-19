import Foundation

/// A category forest in display order. Sibling order follows the source array.
public struct CategoryTree: Sendable {
    public let ordered: [RecordingCategory]
    private let byID: [UUID: RecordingCategory]
    private let groups: [UUID?: [RecordingCategory]]

    public init(_ categories: [RecordingCategory]) {
        var seen = Set<UUID>()
        let unique = categories.filter { seen.insert($0.id).inserted }
        var nodes = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0) })
        var resolved = Set<UUID>()

        // Make every parent chain reach a root. Detach one edge for each cycle
        // and retain every other relationship, including descendants of orphans.
        for category in unique where !resolved.contains(category.id) {
            var chain = Set<UUID>()
            var current = category.id
            while !resolved.contains(current) {
                guard chain.insert(current).inserted,
                      let parent = nodes[current]?.parentID, nodes[parent] != nil else {
                    nodes[current]?.parentID = nil
                    break
                }
                current = parent
            }
            resolved.formUnion(chain)
        }
        byID = nodes
        let normalized = unique.compactMap { nodes[$0.id] }
        groups = Dictionary(grouping: normalized, by: \.parentID)

        var stack = Array((groups[nil] ?? []).reversed())
        var result: [RecordingCategory] = []
        result.reserveCapacity(unique.count)
        while let next = stack.popLast() {
            result.append(next)
            if let children = groups[next.id] { stack.append(contentsOf: children.reversed()) }
        }
        ordered = result
    }

    public func children(of parentID: UUID?) -> [RecordingCategory] {
        groups[parentID] ?? []
    }

    public func path(to id: UUID) -> [RecordingCategory] {
        var path: [RecordingCategory] = []
        var current = byID[id]
        while let node = current {
            path.append(node)
            current = node.parentID.flatMap { byID[$0] }
        }
        return path.reversed()
    }

    public func canMove(_ id: UUID, to parentID: UUID?) -> Bool {
        guard byID[id] != nil else { return false }
        var current = parentID
        while let ancestor = current {
            guard ancestor != id, let node = byID[ancestor] else { return false }
            current = node.parentID
        }
        return true
    }

    /// Move a subtree before a sibling, or append it to the destination's children.
    public func moving(_ id: UUID, to parentID: UUID?, before siblingID: UUID? = nil) -> [RecordingCategory]? {
        guard canMove(id, to: parentID), var node = byID[id] else { return nil }
        if let siblingID {
            guard let sibling = byID[siblingID], sibling.parentID == parentID else { return nil }
            if siblingID == id { return ordered }
        }
        node.parentID = parentID
        var result = ordered.filter { $0.id != id }
        let insertion = siblingID.flatMap { sibling in result.firstIndex { $0.id == sibling } } ?? result.endIndex
        result.insert(node, at: insertion)
        return CategoryTree(result).ordered
    }

    /// Remove a category and promote its direct children into its position.
    public func removing(_ id: UUID) -> [RecordingCategory] {
        guard let removed = byID[id] else { return ordered }
        return ordered.compactMap { node in
            guard node.id != id else { return nil }
            var retained = node
            if retained.parentID == id { retained.parentID = removed.parentID }
            return retained
        }
    }
}
