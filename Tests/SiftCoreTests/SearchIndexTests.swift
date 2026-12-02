import Foundation
import XCTest
@testable import SiftCore

final class SearchIndexTests: XCTestCase {
    private func root() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testEmptyCreateClearAndReopen() async throws {
        let path = try root(), doc = RecordingDocument(title: "Test")
        let index = LibrarySearchIndex(rootURL: path)
        try await index.upsert(doc)
        let initial = try await index.statistics(), empty = try await index.search("test")
        XCTAssertFalse(initial.isReady); XCTAssertEqual(initial.byteCount, 0); XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: path.path).isEmpty)
        try await index.rebuild(documents: [])
        let ready = try await LibrarySearchIndex(rootURL: path).statistics()
        XCTAssertTrue(ready.isReady); XCTAssertEqual(ready.docCount, 0); XCTAssertNotNil(ready.builtAt)
        XCTAssertGreaterThan(ready.byteCount, 0)
        try await index.clear()
        let cleared = try await index.statistics()
        XCTAssertFalse(cleared.isReady); XCTAssertEqual(cleared.byteCount, 0)
    }

    func testAllFieldsKoreanSubstringsRankingAndLiterals() async throws {
        let store = LibrarySearchIndex(rootURL: try root())
        let doc = RecordingDocument(title: "Budget · 서울", tags: ["résumé"], segments: [
            .init(start: 17.5, end: 23, text: "다음주금요일 회의입니다.", origin: .live)
        ], summary: "Public demonstration", notes: String(repeating: "earlier ", count: 160) + "Échéance Alpha-Beta")
        let other = RecordingDocument(title: "Another", notes: "budget")
        try await store.rebuild(documents: [other, doc])
        for (query, field) in [("budg", "title"), ("서울", "title"), ("금요일", "transcript"), ("요", "transcript"),
                               ("demons", "summary"), ("resume", "tags"), ("\"Alpha-Beta\"*", "notes")] {
            let hits = try await store.search(query)
            let first = try XCTUnwrap(hits.first)
            XCTAssertEqual(first.recordingID, doc.id, query); XCTAssertEqual(first.matchField, field, query)
            XCTAssertEqual(first.time, field == "transcript" ? 17.5 : nil)
            if field == "notes" { XCTAssertTrue(first.snippet.contains("Alpha-Beta")); XCTAssertLessThan(first.snippet.count, 210) }
        }
        for query in ["", "  ", "\"***():-", "(none OR missing)*"] {
            let hits = try await store.search(query)
            XCTAssertTrue(hits.isEmpty)
        }
        let limited = try await store.search("budget", limit: 1)
        XCTAssertEqual(limited.map(\.id), [doc.id])
    }

    func testCorrectedActiveTranscriptOnlyUpdatesDeletesAndPersists() async throws {
        let path = try root(), first = LibrarySearchIndex(rootURL: path)
        var doc = RecordingDocument(title: "Topic", segments: [.init(start: 0, end: 1, text: "historic", origin: .live)])
        doc.applyFinalTranscript([.init(start: 2, end: 4, text: "uncorrected")])
        try doc.editSegment(id: XCTUnwrap(doc.displaySegments.first?.id), text: "인계 완료")
        try await first.rebuild(documents: [doc])
        let reopened = LibrarySearchIndex(rootURL: path)
        for hidden in ["historic", "uncorrected"] {
            let rows = try await reopened.search(hidden); XCTAssertTrue(rows.isEmpty)
        }
        let corrected = try await reopened.search("인계"); XCTAssertEqual(corrected.first?.time, 2)
        doc.notes = "temporaryword"; try await reopened.upsert(doc)
        doc.notes = "changedword"; try await first.upsert(doc)
        let old = try await reopened.search("temporaryword"), current = try await first.search("changedword")
        XCTAssertTrue(old.isEmpty); XCTAssertEqual(current.first?.recordingID, doc.id)
        try await reopened.remove(id: doc.id)
        let deleted = try await first.search("인계"), stats = try await first.statistics()
        XCTAssertTrue(deleted.isEmpty); XCTAssertEqual(stats.docCount, 0)
    }

    func testLivePassageMatchesIndexedLiteralTermAndPrefixSemantics() async throws {
        let index = LibrarySearchIndex(rootURL: try root())
        let passage = "Alpha project launches in MARCH. Résumé 다음주금요일, 회의록 dev미팅. Straße."
        let document = RecordingDocument(title: "", notes: passage)
        try await index.rebuild(documents: [document])
        let cases: [(String, Bool)] = [
            ("march alp", true), ("\"résu–ALP\"*", true), ("resume", true), ("프로젝트", false),
            ("요일", true), ("금일", false), ("금 요", true), ("요", true), ("팅", true),
            ("록 march", true), ("dev미", true), ("ev미", false), ("pha", false),
            ("stras", false), ("straß", true), ("alp absent", false), ("***", false),
            (String(repeating: "a", count: 2_049), false), (Array(repeating: "alp", count: 33).joined(separator: " "), false)
        ]
        for (query, expected) in cases {
            let indexed = try await index.search(query)
            XCTAssertEqual(indexed.map(\.id), expected ? [document.id] : [], query)
            XCTAssertEqual(LibrarySearchIndex.matches(passage, query: query), expected, query)
        }
    }

    func testCancelledRebuildPreservesPriorSnapshot() async throws {
        let index = LibrarySearchIndex(rootURL: try root())
        let original = RecordingDocument(title: "Original")
        try await index.rebuild(documents: [original])
        let before = try await index.statistics()
        let replacement = (0..<12).map { RecordingDocument(title: "Replacement \($0)") }
        let worker = Task {
            try await index.rebuild(documents: replacement) { done, _ in
                if done == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { try await worker.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        let old = try await index.search("Original"), rejected = try await index.search("Replacement"), after = try await index.statistics()
        XCTAssertEqual(old.first?.recordingID, original.id); XCTAssertTrue(rejected.isEmpty)
        XCTAssertEqual(after.builtAt, before.builtAt); XCTAssertEqual(after.docCount, 1)
    }

    func testSynchronizationReconcilesVersionsAndDeletionsWithoutRebuilding() async throws {
        let index = LibrarySearchIndex(rootURL: try root())
        var changed = RecordingDocument(title: "oldword", updatedAt: Date(timeIntervalSince1970: 100))
        let deleted = RecordingDocument(title: "deletedword"), new = RecordingDocument(title: "newword")
        let disabled = try await index.synchronize(documents: [changed]); XCTAssertFalse(disabled)
        try await index.rebuild(documents: [changed, deleted])
        let before = try await index.statistics()
        let unchanged = try await index.synchronize(documents: [deleted, changed]); XCTAssertFalse(unchanged)
        changed.title = "updatedword"; changed.updatedAt = Date(timeIntervalSince1970: 101)
        let reconciled = try await index.synchronize(documents: [changed, new]); XCTAssertTrue(reconciled)
        for word in ["oldword", "deletedword"] { let hits = try await index.search(word); XCTAssertTrue(hits.isEmpty) }
        for d in [changed, new] { let hits = try await index.search(d.title); XCTAssertEqual(hits.first?.id, d.id) }
        let after = try await index.statistics()
        XCTAssertEqual(after.docCount, 2); XCTAssertEqual(after.builtAt, before.builtAt)
    }

    func testUpdatesQueuedDuringRebuildAndClearCannotResurrectIndex() async throws {
        let index = LibrarySearchIndex(rootURL: try root())
        let reached = expectation(description: "Snapshot transaction started")
        let release = DispatchSemaphore(value: 0)
        let original = RecordingDocument(title: "oldname", updatedAt: Date(timeIntervalSince1970: 100))
        let removed = RecordingDocument(title: "removedname")
        let rebuild = Task {
            try await index.rebuild(documents: [original, removed]) { done, _ in
                if done == 1 { reached.fulfill(); _ = release.wait(timeout: .now() + 4) }
            }
        }
        await fulfillment(of: [reached], timeout: 3)
        let mutation = Task {
            var edit = original; edit.title = "newname"; edit.updatedAt = Date(timeIntervalSince1970: 101)
            try await index.upsert(edit); try await index.upsert(original); try await index.remove(id: removed.id)
        }
        release.signal()
        try await rebuild.value; try await mutation.value
        let hits = try await index.search("newname"); XCTAssertEqual(hits.first?.id, original.id)
        let gone = try await index.search("removedname"); XCTAssertTrue(gone.isEmpty)
        try await index.clear(); try await index.upsert(original)
        let disabled = try await index.statistics(); XCTAssertFalse(disabled.isReady)
    }

    func testLinkedDirectoryDatabaseAndJournalAreRejected() async throws {
        let path = try root(), outside = try root(), fm = FileManager.default
        let index = LibrarySearchIndex(rootURL: path), directory = path.appendingPathComponent("SearchIndex")
        try fm.createSymbolicLink(at: directory, withDestinationURL: outside)
        do { try await index.rebuild(documents: []); XCTFail("Accepted linked index directory") } catch {}
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
        try fm.removeItem(at: directory); try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let target = outside.appendingPathComponent("keep"); try Data([1, 2]).write(to: target)
        for name in ["library.sqlite3", "library.sqlite3-journal"] {
            let link = directory.appendingPathComponent(name)
            try fm.createSymbolicLink(at: link, withDestinationURL: target)
            do { try await index.rebuild(documents: []); XCTFail("Accepted linked \(name)") } catch {}
            do { try await index.clear(); XCTFail("Cleared through a link") } catch {}
            XCTAssertEqual(try Data(contentsOf: target), Data([1, 2])); try fm.removeItem(at: link)
        }
        let database = directory.appendingPathComponent("library.sqlite3")
        try fm.linkItem(at: target, to: database)
        do { try await index.rebuild(documents: []); XCTFail("Opened an externally linked inode") } catch {}
        do { try await index.clear(); XCTFail("Removed an externally linked inode") } catch {}
        XCTAssertEqual(try Data(contentsOf: target), Data([1, 2]))
        try fm.removeItem(at: database)
        let unrelated = directory.appendingPathComponent("keep.json")
        try Data([3]).write(to: unrelated)
        try await index.rebuild(documents: [RecordingDocument(title: "Indexed")])
        try await index.clear()
        XCTAssertEqual(try Data(contentsOf: unrelated), Data([3]))
    }
}
