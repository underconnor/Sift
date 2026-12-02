import CSQLite
import Foundation
import XCTest
@testable import SiftCore

final class SearchIndexPrivacyTests: XCTestCase {
    private func fixture() throws -> (URL, LibrarySearchIndex) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return (root, LibrarySearchIndex(rootURL: root))
    }

    private func indexContains(_ token: String, root: URL) throws -> Bool {
        let directory = root.appendingPathComponent("SearchIndex")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try files.contains { try Data(contentsOf: $0).range(of: Data(token.utf8)) != nil }
    }

    func testDeletedTranscriptLeavesNoDistinctiveRawOrFoldedIndexTokenAfterReopen() async throws {
        let (root, index) = try fixture()
        let marker = "ZEVPHYRQUASARUNIQUEFORREMOVAL"
        var removed = RecordingDocument(title: "Private fixture")
        removed.applyFinalTranscript((0..<60).map { i in
            .init(start: Double(i), end: Double(i + 1), text: "Spoken sentence \(i) \(marker) " + String(repeating: " sample", count: 40))
        })
        let kept = RecordingDocument(title: "Remaining searchable fixture", notes: "persistedanchor")
        try await index.rebuild(documents: [removed, kept])
        XCTAssertTrue(try indexContains(marker, root: root))
        XCTAssertTrue(try indexContains(marker.lowercased(), root: root))
        try await index.remove(id: removed.id)
        let reopened = LibrarySearchIndex(rootURL: root)
        let removedHits = try await reopened.search(marker), keptHits = try await reopened.search("persistedanchor")
        XCTAssertTrue(removedHits.isEmpty)
        XCTAssertEqual(keptHits.map(\.id), [kept.id])
        XCTAssertFalse(try indexContains(marker, root: root), "Raw text remains in a live index file")
        XCTAssertFalse(try indexContains(marker.lowercased(), root: root), "FTS term remains in a live index file")
    }

    func testLegacySynchronizationIndexesVisibleUnmatchedEditsAndKeepsHistoryOut() async throws {
        let (root, index) = try fixture()
        let original = TranscriptSegment(start: 1, end: 4, text: "excludedhistoricaltext")
        var document = RecordingDocument(title: "Revised")
        document.applyFinalTranscript([original])
        try document.editSegment(id: original.id, text: "preservedcorrection")
        document.applyFinalTranscript([.init(start: 12, end: 16, text: "newcanonical")])
        XCTAssertEqual(document.unmatchedEdits.map(\.text), ["preservedcorrection"])
        var previousIndexDocument = document
        previousIndexDocument.segments.removeAll { $0.origin == .edited }
        try await index.rebuild(documents: [previousIndexDocument])
        _ = try SearchIndexDirectory.use(rootURL: root, create: false, writing: true) { directory in
            let db = try XCTUnwrap(directory.connect())
            try db.execute("PRAGMA user_version=1")
        }
        let changed = try await index.synchronize(documents: [document])
        XCTAssertTrue(changed)
        let correction = try await index.search("preservedcorrection"), hidden = try await index.search("excludedhistoricaltext")
        XCTAssertEqual(correction.first?.id, document.id)
        XCTAssertEqual(correction.first?.time, 1)
        XCTAssertEqual(correction.first?.matchField, "transcript")
        XCTAssertTrue(hidden.isEmpty)
    }

    func testUpgradeScrubsBytesFromRecordingDeletedBeforeMigration() async throws {
        let (root, index) = try fixture()
        let marker = "WQZORIGINALLEGACYRESIDUE"
        let old = RecordingDocument(title: marker, notes: String(repeating: marker + " ", count: 150))
        let kept = RecordingDocument(title: "Retained example")
        try await index.rebuild(documents: [old, kept])
        _ = try SearchIndexDirectory.use(rootURL: root, create: false, writing: true) { directory in
            let db = try XCTUnwrap(directory.connect())
            try db.execute("PRAGMA secure_delete=OFF; PRAGMA user_version=1;")
            if sqlite3_libversion_number() >= 3_042_000 {
                try db.execute("INSERT INTO passages(passages,rank) VALUES('secure-delete',0)")
            }
            let id = old.id.uuidString
            try db.execute("""
                DELETE FROM passages WHERE rowid IN (SELECT rowid FROM fields WHERE doc='\(id)');
                DELETE FROM fields WHERE doc='\(id)';
                DELETE FROM docs WHERE id='\(id)';
                """)
        }
        XCTAssertTrue(try indexContains(marker, root: root))
        XCTAssertTrue(try indexContains(marker.lowercased(), root: root))
        let changed = try await index.synchronize(documents: [kept])
        XCTAssertTrue(changed)
        XCTAssertFalse(try indexContains(marker, root: root))
        XCTAssertFalse(try indexContains(marker.lowercased(), root: root))
        let keptHits = try await index.search("Retained")
        XCTAssertEqual(keptHits.map(\.id), [kept.id])
    }
}
