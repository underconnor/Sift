import Foundation
import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class AutomaticSearchIndexTests: XCTestCase {
    func testEmptyLibraryBuildsOnLaunchAndClearLastsUntilNextLaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        let store = try LibraryStore(rootURL: directory)
        let disk = LibrarySearchIndex(rootURL: directory)
        let model = WorkspaceModel(library: store, apiKeyLoader: { nil })
        model.refreshSearchIndexOnLaunch()
        await model.searchIndexOperation?.value
        let built = try await disk.statistics()
        XCTAssertTrue(built.isReady, "An empty library should be ready for its first incremental write.")
        XCTAssertEqual(built.docCount, 0)

        model.clearSearchIndex()
        await model.searchIndexOperation?.value
        model.refreshSearchIndexOnLaunch()
        await model.searchIndexOperation?.value
        let cleared = try await disk.statistics()
        XCTAssertFalse(cleared.isReady, "A repeated activation should honor an explicit clear in this session.")

        let reopened = WorkspaceModel(library: store, apiKeyLoader: { nil })
        reopened.refreshSearchIndexOnLaunch()
        await reopened.searchIndexOperation?.value
        let restored = try await disk.statistics()
        XCTAssertTrue(restored.isReady)
    }

    func testFirstBuildReflectsOverlappingEditsDeletionAndLiveSpeech() async throws {
        let edited = RecordingDocument(title: "Edited", notes: "original contents")
        let removed = RecordingDocument(title: "Discarded")
        let live = RecordingDocument(title: "In progress", segments: [.init(start: 8, end: 10, text: "opening words")])
        let (model, store) = try workspace(for: edited, additional: [removed, live])
        let disk = LibrarySearchIndex(rootURL: store.rootURL)
        model.refreshSearchIndexOnLaunch()
        XCTAssertTrue(model.patch(id: edited.id) { $0.notes = "updated contents" })
        model.deleteRecording(removed.id)
        model.recordingID = live.id
        XCTAssertTrue(model.patch(id: live.id, persist: false) { $0.segments[0].text = "새로운 실시간 문장" })

        let fresh = await model.findRecordings("updated")
        let previous = await model.findRecordings("original")
        let deleted = await model.findRecordings("Discarded")
        let inProgress = await model.findRecordings("실시간")
        XCTAssertEqual(fresh.map(\.id), [edited.id])
        XCTAssertTrue(previous.isEmpty)
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertEqual(inProgress.first?.time, 8)
        await model.searchIndexOperation?.value
        await model.searchIndexUpdateTask?.value

        let saved = try await disk.search("updated")
        let onDiskDeleted = try await disk.search("Discarded")
        let stats = try await disk.statistics()
        XCTAssertEqual(saved.map(\.id), [edited.id])
        XCTAssertTrue(onDiskDeleted.isEmpty)
        XCTAssertEqual(stats.docCount, 2)
        model.recordingID = nil
        XCTAssertTrue(model.patch(id: live.id) { $0.segments = [.init(start: 8, end: 10, text: "최종 발언")] })
        await model.searchIndexUpdateTask?.value
        let finalized = try await disk.search("최종")
        XCTAssertEqual(finalized.first?.id, live.id)
    }

    func testMissingManifestAndRestoredRetryRefreshSearchResults() async throws {
        let original = RecordingDocument(title: "Archived discussion")
        let (model, store) = try workspace(for: original)
        let disk = LibrarySearchIndex(rootURL: store.rootURL)
        model.refreshSearchIndexOnLaunch()
        await model.searchIndexOperation?.value

        let beforeRemoval = model.searchContentRevision
        try store.delete(id: original.id)
        XCTAssertFalse(model.patch(id: original.id) { $0.notes = "Unwritten change" })
        XCTAssertGreaterThan(model.searchContentRevision, beforeRemoval)
        let missing = await model.findRecordings("Archived")
        XCTAssertTrue(missing.isEmpty)
        await model.searchIndexUpdateTask?.value
        let stale = try await disk.search("Archived")
        XCTAssertTrue(stale.isEmpty)

        var restored = original
        restored.title = "Recovered discussion"
        try store.save(restored)
        let beforeRestore = model.searchContentRevision
        XCTAssertTrue(model.restoreDocumentForRetry(id: restored.id))
        XCTAssertGreaterThan(model.searchContentRevision, beforeRestore)
        let found = await model.findRecordings("Recovered")
        XCTAssertEqual(found.map(\.id), [original.id])
        await model.searchIndexUpdateTask?.value
        let indexed = try await disk.search("Recovered")
        XCTAssertEqual(indexed.map(\.id), [original.id])
    }

    func testLaterFragmentKeepsItsSearchTargetBeforeAndAfterIndexing() async throws {
        let recording = RecordingDocument(title: "Planning", segments: [
            .init(start: 2, end: 4, text: "launch roadmap"),
            .init(start: 4, end: 7, text: "Friday planning milestone")
        ])
        let (model, _) = try workspace(for: recording)
        let fallback = await model.findRecordings("Friday milestone")
        let splitFallback = await model.findRecordings("roadmap Friday")
        model.refreshSearchIndexOnLaunch()
        await model.searchIndexOperation?.value
        let indexed = await model.findRecordings("Friday milestone")
        let splitIndexed = await model.findRecordings("roadmap Friday")
        XCTAssertEqual(fallback.first?.time, 4)
        XCTAssertEqual(indexed, fallback)
        XCTAssertEqual(splitIndexed, splitFallback)
    }

    func testPendingDeletionKeepsFortyResultLimitAndRefillsStaleHits() async throws {
        let recordings = (0..<42).map { RecordingDocument(title: "Match " + String($0)) }
        let other = RecordingDocument(title: "Separate")
        let (model, _) = try workspace(for: other, additional: recordings)
        model.refreshSearchIndexOnLaunch()
        await model.searchIndexOperation?.value
        model.deleteRecording(other.id)
        let limited = await model.findRecordings("Match")
        XCTAssertEqual(limited.count, 40)

        let removedID = try XCTUnwrap(limited.first?.id)
        model.deleteRecording(removedID)
        let refilled = await model.findRecordings("Match")
        XCTAssertEqual(refilled.count, 40)
        XCTAssertFalse(refilled.contains(where: { $0.id == removedID }))
        await model.searchIndexUpdateTask?.value
    }

    func testRelaunchSynchronizesOfflineChangesWithoutRebuilding() async throws {
        let original = RecordingDocument(title: "Old title")
        let removed = RecordingDocument(title: "Obsolete")
        let (first, store) = try workspace(for: original, additional: [removed])
        let disk = LibrarySearchIndex(rootURL: store.rootURL)
        first.refreshSearchIndexOnLaunch()
        await first.searchIndexOperation?.value
        let built = try await disk.statistics()
        XCTAssertNotNil(built.builtAt)

        _ = try store.update(id: original.id) { $0.title = "Revised title" }
        try store.delete(id: removed.id)
        let added = RecordingDocument(title: "신규 안건")
        try store.save(added)
        let reopened = WorkspaceModel(library: store, apiKeyLoader: { nil })
        reopened.refreshSearchIndexOnLaunch()
        let immediate = await reopened.findRecordings("Revised")
        XCTAssertEqual(immediate.map(\.id), [original.id])
        await reopened.searchIndexOperation?.value
        let revised = try await disk.search("Revised")
        let deleted = try await disk.search("Obsolete")
        let inserted = try await disk.search("안건")
        let updated = try await disk.statistics()
        XCTAssertEqual(revised.map(\.id), [original.id])
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertEqual(inserted.map(\.id), [added.id])
        XCTAssertEqual(updated.builtAt, built.builtAt)
    }
}
