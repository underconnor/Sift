import Foundation
import XCTest
import SiftCore
@testable import SiftApp

@MainActor
final class LibraryOrganizationTests: XCTestCase {
    func testCompactIndentsLeaveRoomForLectureTitlesEvenInDeepFolders() {
        XCTAssertEqual(SidebarLayout.recordingInset(0), 8)
        XCTAssertEqual(SidebarLayout.recordingInset(2), 30)
        for depth in 1...60 {
            let folder = SidebarLayout.folderInset(depth - 1)
            let title = SidebarLayout.recordingInset(depth)
            XCTAssertGreaterThan(title, folder)
            XCTAssertGreaterThanOrEqual(title, SidebarLayout.recordingInset(depth - 1))
            // Minimum width, outer padding, and the fixed favorite button area.
            XCTAssertGreaterThanOrEqual(215 - 20 - 29 - title, 106)
        }
    }

    func testFlatFavoritesDoNotExposeHiddenFolderDropTargets() throws {
        let folder = RecordingCategory(name: "Course")
        var note = RecordingDocument(title: "Lecture", categoryID: folder.id)
        note.isFavorite = true
        let (model, _) = try workspace(for: note)
        model.categories = [folder]
        func row() -> SidebarRow? { model.sidebarRows(collapsed: []).first { $0.id == .recording(note.id) } }
        XCTAssertEqual(row()?.memberDropTarget, .folder(folder.id))
        model.filter = .favorites
        XCTAssertNil(row()?.memberDropTarget)
        model.filter = .all
        model.search = "Changed"
        XCTAssertNil(row())
        model.documents[0].title = "Changed"
        XCTAssertEqual(row()?.document?.title, "Changed")
        model.categories = []
        XCTAssertNil(row()?.memberDropTarget)
    }

    func testStaleFolderEditRefreshesOnlyTheOutlineAndAllowsRetry() throws {
        let draft = RecordingDocument(title: "Lecture")
        let (model, store) = try workspace(for: draft)
        let course = try XCTUnwrap(model.addCategory(name: "Course"))
        let external = RecordingCategory(name: "Seminar")
        try store.saveCategories(model.categories + [external])
        XCTAssertTrue(model.patch(id: draft.id, persist: false) { $0.notes = "Uncommitted" })
        XCTAssertFalse(model.renameCategory(id: course, name: "AI"))
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.categories.map(\.name), ["Course", "Seminar"])
        XCTAssertTrue(model.renameCategory(id: course, name: "AI"))
        XCTAssertEqual(try store.categories().map(\.name), ["AI", "Seminar"])
        XCTAssertEqual(model.documents.first?.notes, "Uncommitted")
    }

    func testParentFilterAndSearchFindNestedRecording() throws {
        let year = UUID(), course = UUID()
        let lecture = RecordingDocument(title: "1강", categoryID: course)
        let (model, store) = try workspace(for: lecture, additional: [.init(title: "Unrelated")])
        let rows = [["id": year.uuidString, "name": "26수업", "color": "#527F71"],
                    ["id": course.uuidString, "name": "인공지능입문", "color": "#527F71", "parentID": year.uuidString]]
        try JSONSerialization.data(withJSONObject: rows).write(to: store.rootURL.appendingPathComponent("categories.json"))
        try model.reload()
        model.filter = .category(year)
        XCTAssertEqual(model.visibleDocuments.map(\.id), [lecture.id])
        model.filter = .all
        model.search = "인공지능"
        XCTAssertEqual(model.visibleDocuments.map(\.id), [lecture.id])
    }

    func testMoveAndStarPersistWithoutChangingTranscriptOrNotes() throws {
        let note = RecordingDocument(title: "Week 1", segments: [.init(start: 0, end: 2, text: "Hello")], notes: "Memo")
        let (model, store) = try workspace(for: note)
        let year = try XCTUnwrap(model.addCategory(name: "26수업"))
        let course = try XCTUnwrap(model.addCategory(name: "인공지능입문", parentID: year))
        XCTAssertTrue(model.moveRecording(note.id, to: course))
        let before = try store.load(id: note.id).updatedAt
        XCTAssertTrue(model.moveRecording(note.id, to: course))
        XCTAssertEqual(try store.load(id: note.id).updatedAt, before)
        XCTAssertTrue(model.setFavorite(note.id, true))
        XCTAssertFalse(model.moveRecording(note.id, to: UUID()))
        try model.reload()
        model.filter = .favorites
        XCTAssertEqual(model.visibleDocuments.map(\.id), [note.id])
        let saved = try store.load(id: note.id)
        XCTAssertTrue(saved.isFavorite)
        XCTAssertEqual(saved.categoryID, course)
        XCTAssertEqual(saved.segments, note.segments)
        XCTAssertEqual(saved.notes, "Memo")
        XCTAssertTrue(model.setFavorite(note.id, false))
        XCTAssertEqual(model.visibleDocuments.count, 0)
        XCTAssertEqual(try store.load(id: note.id).categoryID, course)
    }

    func testReorderMoveAndRemovePromotesChildrenAndRecordings() throws {
        let note = RecordingDocument(title: "Workshop")
        let (model, store) = try workspace(for: note)
        let first = try XCTUnwrap(model.addCategory(name: "First"))
        let second = try XCTUnwrap(model.addCategory(name: "Second"))
        let child = try XCTUnwrap(model.addCategory(name: "Child", parentID: second))
        XCTAssertTrue(model.reorderCategory(second, offset: -1))
        XCTAssertEqual(try store.categories().map(\.name), ["Second", "Child", "First"])
        XCTAssertFalse(model.moveCategory(second, to: child))
        XCTAssertFalse(model.reorderCategory(second, offset: -1))
        XCTAssertTrue(model.moveCategory(second, to: first))
        XCTAssertTrue(model.moveRecording(note.id, to: second))
        XCTAssertEqual(model.folderPath(child), "First / Second / Child")
        let middle = try XCTUnwrap(model.categories.first { $0.id == second })
        model.removeCategory(middle)
        try model.reload()
        XCTAssertEqual(try store.load(id: note.id).categoryID, first)
        XCTAssertEqual(model.folderPath(child), "First / Child")
        XCTAssertTrue(model.moveRecording(note.id, to: nil))
        XCTAssertNil(try store.load(id: note.id).categoryID)
    }

    func testCollapseAndSearchKeepAncestryWithoutUnfiledPlaceholder() throws {
        let year = RecordingCategory(name: "26수업")
        let course = RecordingCategory(name: "인공지능입문", parentID: year.id)
        let note = RecordingDocument(title: "Week 1", categoryID: course.id)
        let (model, _) = try workspace(for: note)
        model.categories = [year, course]
        let rows = model.sidebarRows(collapsed: [])
        XCTAssertEqual(rows.map(\.id), [.folder(year.id), .folder(course.id), .recording(note.id)])
        XCTAssertEqual(rows.map(\.depth), [0,1,2])
        XCTAssertEqual(model.sidebarRows(collapsed: [year.id]).map(\.id), [.folder(year.id)])
        model.search = "Week"
        XCTAssertEqual(model.sidebarRows(collapsed: [year.id]).map(\.id), [.folder(year.id), .folder(course.id), .recording(note.id)])
    }

    func testLooseAndOrphanedRecordingsStayAtRootAndCannotActAsFolderTargets() throws {
        let course = RecordingCategory(name: "Deep learning")
        let filed = RecordingDocument(title: "Lesson 1", categoryID: course.id)
        let loose = RecordingDocument(title: "Lesson 2")
        let orphan = RecordingDocument(title: "Lesson 3", categoryID: UUID())
        let (model, _) = try workspace(for: filed, additional: [loose, orphan])
        model.categories = [course]
        for query in ["", "Lesson"] {
            model.search = query
            let rows = model.sidebarRows(collapsed: [])
            XCTAssertEqual(rows.count, 4)
            XCTAssertEqual(rows.map(\.startsLooseRecordings), [false, false, true, false])
            for doc in [loose, orphan] {
                let row = try XCTUnwrap(rows.first { $0.id == .recording(doc.id) })
                XCTAssertEqual(row.depth, 0)
                XCTAssertNil(row.memberDropTarget)
            }
            XCTAssertEqual(rows.filter { $0.document == nil }.map(\.id), [.folder(course.id)])
            XCTAssertEqual(SidebarDropTarget(item: .folder(course.id), position: .after).guideRow(in: rows), .recording(filed.id))
        }
        model.search = ""
        XCTAssertEqual(model.sidebarRows(collapsed: [course.id]).compactMap(\.document).count, 2)
        model.search = "Lesson 2"
        XCTAssertEqual(model.sidebarRows(collapsed: []).map(\.startsLooseRecordings), [false])
    }

    func testFolderDragEdgesReorderAndCenterNests() throws {
        let (model, _) = try workspace(for: RecordingDocument(title: "Synthetic"))
        let a = try XCTUnwrap(model.addCategory(name: "A"))
        let b = try XCTUnwrap(model.addCategory(name: "B"))
        let c = try XCTUnwrap(model.addCategory(name: "C"))
        XCTAssertTrue(model.applyDrop(.folder(c), on: .folder(a), position: .before))
        XCTAssertEqual(model.categories.map(\.name), ["C","A","B"])
        XCTAssertTrue(model.applyDrop(.folder(c), on: .folder(b), position: .after))
        XCTAssertEqual(model.categories.map(\.name), ["A","B","C"])
        XCTAssertTrue(model.applyDrop(.folder(b), on: .folder(a), position: .inside))
        XCTAssertFalse(model.applyDrop(.folder(a), on: .folder(b), position: .inside))
        XCTAssertEqual(model.folderPath(b), "A / B")
        XCTAssertTrue(model.applyDrop(.folder(b), on: .root, position: .inside))
        XCTAssertEqual(model.folderPath(b), "B")
    }

    func testDroppingInsideExistingParentKeepsSiblingOrder() throws {
        let (model, store) = try workspace(for: RecordingDocument(title: "Synthetic"))
        let year = try XCTUnwrap(model.addCategory(name: "Year"))
        let course = try XCTUnwrap(model.addCategory(name: "Course", parentID: year))
        _ = try XCTUnwrap(model.addCategory(name: "Seminar", parentID: year))
        _ = try XCTUnwrap(model.addCategory(name: "Project"))
        let prior = model.categories
        XCTAssertFalse(model.applyDrop(.folder(course), on: .folder(year), position: .inside))
        XCTAssertFalse(model.applyDrop(.folder(year), on: .root, position: .inside))
        XCTAssertEqual(try store.categories(), prior)
        XCTAssertTrue(model.applyDrop(.folder(course), on: .folder(year), position: .after))
        XCTAssertEqual(model.categories.map(\.name), ["Year", "Seminar", "Course", "Project"])
    }

    func testDroppingOnStarPreservesFolderAndUnfiledKeepsTheStar() throws {
        let doc = RecordingDocument(title: "Lecture")
        let (model, store) = try workspace(for: doc)
        let folder = try XCTUnwrap(model.addCategory(name: "Course"))
        XCTAssertTrue(model.applyDrop(.recording(doc.id), on: .folder(folder), position: .inside))
        XCTAssertTrue(model.applyDrop(.recording(doc.id), on: .favorites, position: .inside))
        XCTAssertEqual(try store.load(id: doc.id).categoryID, folder)
        XCTAssertTrue(model.applyDrop(.recording(doc.id), on: .root, position: .inside))
        XCTAssertFalse(model.applyDrop(.recording(doc.id), on: .root, position: .inside))
        let saved = try store.load(id: doc.id)
        XCTAssertNil(saved.categoryID)
        XCTAssertTrue(saved.isFavorite)
    }

    func testRecordingAlwaysGoesInsideEvenWhenDroppedAtTheEdge() {
        XCTAssertEqual(SidebarDropPosition.at(2, dragging: .recording(UUID())), .inside)
        XCTAssertEqual(SidebarDropPosition.at(2, dragging: .folder(UUID())), .before)
        XCTAssertEqual(SidebarDropPosition.at(16, dragging: .folder(UUID())), .inside)
        XCTAssertEqual(SidebarDropPosition.at(33, dragging: .folder(UUID())), .after)
    }

    func testAfterDropGuideFollowsLastVisibleDescendant() throws {
        let year = RecordingCategory(name: "26수업")
        let course = RecordingCategory(name: "인공지능입문", parentID: year.id)
        let project = RecordingCategory(name: "Next")
        let doc = RecordingDocument(title: "Lecture", categoryID: course.id)
        let (model, _) = try workspace(for: doc)
        model.categories = [year, course, project]
        let expanded = model.sidebarRows(collapsed: [])
        let marker = SidebarDropTarget(item: .folder(year.id), position: .after)
        XCTAssertEqual(marker.guideRow(in: expanded), .recording(doc.id))
        XCTAssertEqual(marker.guideRow(in: model.sidebarRows(collapsed: [course.id])), .folder(course.id))
        XCTAssertEqual(marker.guideRow(in: model.sidebarRows(collapsed: [year.id])), .folder(year.id))
    }
}
