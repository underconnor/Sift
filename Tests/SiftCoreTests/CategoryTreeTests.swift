import Foundation
import XCTest
@testable import SiftCore

final class CategoryTreeTests: XCTestCase {
    func testStaleCategoryEditPreservesOtherWritersUpdate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try LibraryStore(rootURL: root)
        let second = try LibraryStore(rootURL: root)
        let folder = RecordingCategory(name: "Folder")
        let child = RecordingCategory(name: "Child", parentID: folder.id)
        try first.saveCategories([child, folder], expectedCurrent: [])
        let snapshot = try second.categories()
        let extra = RecordingCategory(name: "Extra")
        try first.saveCategories([folder, child, extra], expectedCurrent: [child, folder])
        XCTAssertThrowsError(try second.saveCategories([], expectedCurrent: snapshot))
        XCTAssertEqual(try second.categories(), [folder, child, extra])
    }

    func testSaveRejectsUnreadableExistingCategoriesWithoutReplacingFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("categories.json")
        let malformed = Data("[".utf8)
        try malformed.write(to: url)
        let store = try LibraryStore(rootURL: root)
        XCTAssertThrowsError(try store.saveCategories([RecordingCategory(name: "New")]))
        XCTAssertEqual(try Data(contentsOf: url), malformed)
    }

    func testReordersSubtreesAndAppendsToAnotherParentOrRoot() throws {
        let root = RecordingCategory(name: "Lectures")
        let other = RecordingCategory(name: "Work")
        let first = RecordingCategory(name: "First", parentID: root.id)
        let second = RecordingCategory(name: "Second", parentID: root.id)
        let leaf = RecordingCategory(name: "Leaf", parentID: second.id)
        let tree = CategoryTree([root, first, other, leaf, second])
        let swapped = CategoryTree(try XCTUnwrap(tree.moving(second.id, to: root.id, before: first.id)))
        XCTAssertEqual(swapped.ordered.map(\.id), [root.id, second.id, leaf.id, first.id, other.id])
        let moved = CategoryTree(try XCTUnwrap(swapped.moving(second.id, to: other.id)))
        XCTAssertEqual(moved.ordered.map(\.id), [root.id, first.id, other.id, second.id, leaf.id])
        XCTAssertEqual(moved.children(of: root.id), [first])
        XCTAssertEqual(moved.path(to: leaf.id).map(\.id), [other.id, second.id, leaf.id])
        let promoted = CategoryTree(try XCTUnwrap(moved.moving(second.id, to: nil)))
        XCTAssertEqual(promoted.children(of: nil).map(\.id), [root.id, other.id, second.id])
        XCTAssertEqual(promoted.path(to: leaf.id).map(\.id), [second.id, leaf.id])
        XCTAssertEqual(promoted.moving(other.id, to: nil, before: other.id), promoted.ordered)
    }

    func testRejectsCyclesUnknownIDsAndWrongInsertionParent() {
        let root = RecordingCategory(name: "Root")
        let child = RecordingCategory(name: "Child", parentID: root.id)
        let leaf = RecordingCategory(name: "Leaf", parentID: child.id)
        let tree = CategoryTree([root, child, leaf])
        let unknown = UUID()
        XCTAssertFalse(tree.canMove(root.id, to: root.id))
        XCTAssertNil(tree.moving(root.id, to: leaf.id))
        XCTAssertNil(tree.moving(unknown, to: root.id))
        XCTAssertNil(tree.moving(leaf.id, to: unknown))
        XCTAssertNil(tree.moving(leaf.id, to: nil, before: child.id))
        XCTAssertNil(tree.moving(leaf.id, to: nil, before: unknown))
        XCTAssertEqual(tree.path(to: unknown), [])
    }

    func testRemovalPromotesChildrenAtOriginalSiblingPosition() {
        let root = RecordingCategory(name: "Root")
        let first = RecordingCategory(name: "First", parentID: root.id)
        let middle = RecordingCategory(name: "Middle", parentID: root.id)
        let last = RecordingCategory(name: "Last", parentID: root.id)
        let a = RecordingCategory(name: "A", parentID: middle.id)
        let b = RecordingCategory(name: "B", parentID: middle.id)
        let leaf = RecordingCategory(name: "Leaf", parentID: a.id)
        let tree = CategoryTree([root, first, middle, last, a, b, leaf])
        let result = CategoryTree(tree.removing(middle.id))
        XCTAssertEqual(result.children(of: root.id).map(\.id), [first.id, a.id, b.id, last.id])
        XCTAssertEqual(result.path(to: leaf.id).map(\.id), [root.id, a.id, leaf.id])
        XCTAssertEqual(result.removing(UUID()), result.ordered)
    }

    func testOrphansSelfLinksAndCyclesRecoverWithoutLosingBranches() {
        let missing = UUID()
        let orphan = RecordingCategory(name: "Orphan", parentID: missing)
        var a = RecordingCategory(name: "A")
        let b = RecordingCategory(name: "B", parentID: a.id)
        a.parentID = b.id
        let leaf = RecordingCategory(name: "Leaf", parentID: b.id)
        var selfLink = RecordingCategory(name: "Self")
        selfLink.parentID = selfLink.id
        let categories = [orphan, leaf, b, a, selfLink]
        let tree = CategoryTree(categories)
        XCTAssertEqual(Set(tree.ordered.map(\.id)), Set(categories.map(\.id)))
        XCTAssertEqual(tree.ordered.count, categories.count)
        XCTAssertEqual(tree.children(of: nil).count, 3)
        XCTAssertNil(tree.path(to: orphan.id).first?.parentID)
        XCTAssertNil(tree.path(to: selfLink.id).first?.parentID)
        XCTAssertEqual(tree.path(to: leaf.id).last?.parentID, b.id)
        XCTAssertEqual(CategoryTree(tree.ordered).ordered, tree.ordered)
    }

    func testDeepReverseOrderedHierarchyIsTraversedIteratively() throws {
        var chain: [RecordingCategory] = []
        for level in 0..<12_000 {
            chain.append(RecordingCategory(name: String(level), parentID: chain.last?.id))
        }
        let tree = CategoryTree(chain.reversed())
        let root = try XCTUnwrap(chain.first)
        let leaf = try XCTUnwrap(chain.last)
        XCTAssertEqual(tree.ordered, chain)
        XCTAssertEqual(tree.path(to: leaf.id), chain)
        XCTAssertFalse(tree.canMove(root.id, to: leaf.id))
        XCTAssertEqual(tree.removing(root.id).count, chain.count - 1)
    }

    func testStoreReadsLegacyRootsAndNestedCategoriesInDisplayOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = RecordingCategory(name: "Lectures")
        let child = RecordingCategory(name: "Physics")
        let other = RecordingCategory(name: "Work")
        let url = root.appendingPathComponent("categories.json")
        let rows = [
            ["id": child.id.uuidString, "name": child.name, "color": child.color, "parentID": parent.id.uuidString],
            ["id": other.id.uuidString, "name": other.name, "color": other.color],
            ["id": parent.id.uuidString, "name": parent.name, "color": parent.color]
        ]
        let original = try JSONSerialization.data(withJSONObject: rows)
        try original.write(to: url)
        let store = try LibraryStore(rootURL: root)
        let categories = try store.categories()
        XCTAssertEqual(categories.map(\.id), [other.id, parent.id, child.id])
        XCTAssertEqual(try Data(contentsOf: url), original)

        try store.saveCategories(categories)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: String]])
        XCTAssertEqual(saved.first { $0["id"] == child.id.uuidString }?["parentID"], parent.id.uuidString)
        XCTAssertEqual(try store.categories(), categories)
        XCTAssertThrowsError(try store.saveCategories([parent, parent]))
        XCTAssertEqual(try store.categories(), categories)
    }
}
