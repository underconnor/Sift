import Foundation
import XCTest
@testable import SiftCore

final class SummaryRevisionTests: XCTestCase {
    func testSectionCondensationSurvivesReloadAndOlderRevisionsDefaultToFalse() throws {
        let revision = SummaryRevision(modelID: "local", transcriptFingerprint: "fingerprint", content: "Summary",
                                       generatedTitle: "Title", includedReferences: true, condensedFromSections: true)
        let encoder = LibraryStore.encoder(), decoder = LibraryStore.decoder()
        let bytes = try encoder.encode(revision)
        XCTAssertEqual(try decoder.decode(SummaryRevision.self, from: bytes), revision)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(legacy.removeValue(forKey: "condensedFromSections") as? Bool, true)
        let restored = try decoder.decode(SummaryRevision.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertFalse(restored.condensedFromSections)
        XCTAssertEqual(restored.id, revision.id)
        XCTAssertEqual(restored.content, revision.content)
        XCTAssertTrue(restored.includedReferences)
    }

    func testLegacyManifestPreservesSummaryAndProtectsCustomTitle() throws {
        let created = Date(timeIntervalSince1970: 1_750_000_000)
        let generated = "새 녹음 · \(created.formatted(date: .abbreviated, time: .shortened))"
        for (title, protected) in [(generated, false), ("새 녹음 · 연구 발표", true), ("Methods", true)] {
            let legacy = RecordingDocument(title: title, createdAt: created, summary: "Original summary", notes: "Notes")
            let data = try LibraryStore.encoder().encode(legacy)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            for key in ["summaryRevisions", "titleEditedByUser", "unversionedSummaries"] { object.removeValue(forKey: key) }
            var restored = try LibraryStore.decoder().decode(RecordingDocument.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(restored.summaryRevisions, [])
            XCTAssertEqual(restored.summary, "Original summary")
            XCTAssertEqual(restored.titleEditedByUser, protected)
            let revision = SummaryRevision(modelID: "model-A", transcriptFingerprint: "hash-A", content: "Fresh", generatedTitle: "New title")
            restored.applySummary(revision, replaceTitle: true)
            XCTAssertEqual(restored.title, protected ? title : "New title")
            XCTAssertEqual(restored.summary, "Fresh")
            XCTAssertEqual(restored.unversionedSummaries, ["Original summary"])
            XCTAssertEqual(restored.notes, "Notes")
        }
    }

    func testSummaryRevisionsRoundTripWithoutRollingBackOrReplacingAUserEditedTitle() throws {
        var doc = RecordingDocument(title: "Starting", titleEditedByUser: false)
        let a = SummaryRevision(modelID: "local-A", transcriptFingerprint: "hash-A", content: "First", generatedTitle: "Suggested")
        let b = SummaryRevision(modelID: "local-B", transcriptFingerprint: "hash-B", content: "Second", generatedTitle: "New suggestion", includedReferences: true)
        doc.applySummary(a, replaceTitle: false)
        XCTAssertEqual(doc.title, "Starting")
        doc.title = "My title"
        doc.titleEditedByUser = true
        doc.applySummary(b, replaceTitle: true)
        doc.applySummary(a, replaceTitle: true)
        let restored = try LibraryStore.decoder().decode(RecordingDocument.self, from: LibraryStore.encoder().encode(doc))
        XCTAssertEqual(restored.title, "My title")
        XCTAssertEqual(restored.summary, "Second")
        XCTAssertEqual(restored.summaryRevisions, [a, b])
        XCTAssertEqual(restored.unversionedSummaries, [])
    }
}
