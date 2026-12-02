import Foundation
import XCTest
import SiftCore
@testable import SiftApp

@MainActor
final class TranscriptHistoryTests: XCTestCase {
    func testRestoreFinalKeepsOriginalRowsLinkedCorrectionsAndConcurrentNotes() async throws {
        var document = RecordingDocument(title: "My title", notes: "Draft")
        let original = TranscriptSegment(start: 0, end: 7, text: "Original")
        document.applyFinalTranscript([original, .init(start: 0, end: 7, text: "Overlapping voice")])
        let firstPass = document.activeFinalRevisionID
        try document.editSegment(id: original.id, text: "My correction")
        document.applyFinalTranscript([.init(start: 20, end: 23, text: "New pass")])
        let (model, store) = try workspace(for: document)
        _ = try store.update(id: document.id) { $0.notes = "Concurrent note" }
        XCTAssertTrue(model.restoreTranscriptHistory(id: document.id, choice: .final(firstPass)))
        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.segments, document.segments)
        XCTAssertEqual(saved.activeFinalRevisionID, firstPass)
        XCTAssertEqual(Set(saved.displaySegments.map(\.text)), ["My correction", "Overlapping voice"])
        XCTAssertEqual(saved.title, "My title")
        XCTAssertEqual(saved.notes, "Concurrent note")
    }

    func testLegacyFinalAndLiveCanBothBeRestoredAndNewFinalSupersedesLive() async throws {
        let live = TranscriptSegment(start: 1, end: 4, text: "Live", origin: .live)
        let legacy = TranscriptSegment(start: 8, end: 11, text: "Legacy final")
        var document = RecordingDocument(title: "Legacy", segments: [live, legacy])
        try document.editSegment(id: live.id, text: "Corrected live")
        let encoded = try JSONEncoder().encode(document)
        var legacyManifest = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacyManifest.removeValue(forKey: "prefersLiveCaptions")
        document = try JSONDecoder().decode(RecordingDocument.self, from: JSONSerialization.data(withJSONObject: legacyManifest))
        let (model, store) = try workspace(for: document)
        XCTAssertEqual(document.displaySegments, [legacy])
        XCTAssertTrue(model.restoreTranscriptHistory(id: document.id, choice: .live))
        var saved = try store.load(id: document.id)
        XCTAssertEqual(saved.segments, document.segments)
        XCTAssertEqual(saved.displaySegments.map(\.text), ["Corrected live"])
        XCTAssertEqual(WorkspaceModel.finalizationPrefix(of: saved, through: 6), [live])
        XCTAssertTrue(model.restoreTranscriptHistory(id: document.id, choice: .final(nil)))
        XCTAssertEqual(try store.load(id: document.id).displaySegments, [legacy])
        XCTAssertTrue(model.restoreTranscriptHistory(id: document.id, choice: .live))
        saved = try store.load(id: document.id)
        saved.applyFinalTranscript([.init(start: 25, end: 28, text: "Next complete pass")])
        try store.save(saved)
        XCTAssertEqual(try store.load(id: document.id).displaySegments.map(\.text), ["Next complete pass"])
    }

    func testReferenceRestoreKeepsCanonicalTextAndArchivedReview() async throws {
        let canonical = TranscriptSegment(start: 0, end: 4, text: "Canonical")
        let old = TranscriptSegment(start: 0, end: 4, text: "Old terminology")
        let recent = TranscriptSegment(start: 0, end: 4, text: "New terminology")
        var document = RecordingDocument(title: "Review", segments: [canonical], contextualSegments: [old])
        document.applyContextualTranscript([recent])
        let (model, store) = try workspace(for: document)
        XCTAssertFalse(model.restoreTranscriptHistory(id: document.id, choice: .reference([canonical])))
        XCTAssertTrue(model.restoreTranscriptHistory(id: document.id, choice: .reference([old])))
        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.displaySegments, [canonical])
        XCTAssertEqual(saved.contextualSegments, [old])
        XCTAssertTrue(saved.contextualHistory.contains([recent]))
    }

    func testInFlightAndMissingChoicesCannotChangeTheSavedTranscript() async throws {
        let live = TranscriptSegment(start: 0, end: 1, text: "Live", origin: .live)
        var document = RecordingDocument(title: "Busy", segments: [live])
        document.applyFinalTranscript([.init(start: 0, end: 1, text: "Current")])
        let (model, store) = try workspace(for: document)
        model.recordingID = document.id
        XCTAssertFalse(model.restoreTranscriptHistory(id: document.id, choice: .live))
        model.recordingID = nil
        model.busyRecordings.insert(document.id)
        XCTAssertFalse(model.restoreTranscriptHistory(id: document.id, choice: .live))
        model.busyRecordings.remove(document.id)
        model.pendingCloudSaves[document.id] = .transcript(presetID: "example", segments: [], contextual: [], warnings: [], partial: true)
        XCTAssertFalse(model.restoreTranscriptHistory(id: document.id, choice: .live))
        model.pendingCloudSaves[document.id] = nil
        XCTAssertFalse(model.restoreTranscriptHistory(id: document.id, choice: .final(UUID())))
        XCTAssertEqual(try store.load(id: document.id), document)
    }
}
