import Foundation
import XCTest
@testable import SiftCore

final class PendingFinalizationTests: StoreFixture {
    func testResumeOffsetSurvivesReloadAndStaysNilInLegacyManifest() throws {
        let recording = RecordingDocument(title: "Saved originals", duration: 12, pendingLocalFinalizationFrom: 3.75)
        try store.save(recording)
        let reopened = try LibraryStore(rootURL: store.rootURL)
        XCTAssertEqual(try reopened.load(id: recording.id).pendingLocalFinalizationFrom, 3.75)
        let file = try store.directory(for: recording.id).appendingPathComponent("recording.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(json.removeValue(forKey: "pendingLocalFinalizationFrom") as? Double, 3.75)
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        XCTAssertNil(try reopened.load(id: recording.id).pendingLocalFinalizationFrom)
        try reopened.update(id: recording.id) { $0.pendingLocalFinalizationFrom = 0 }
        XCTAssertEqual(try reopened.load(id: recording.id).pendingLocalFinalizationFrom, 0)
        try reopened.update(id: recording.id) { $0.pendingLocalFinalizationFrom = nil }
        XCTAssertNil(try reopened.load(id: recording.id).pendingLocalFinalizationFrom)
    }

    func testInvalidOffsetsCannotReplaceSavedCheckpointOrBeReadFromDisk() throws {
        var doc = RecordingDocument(title: "Pending", duration: 4, pendingLocalFinalizationFrom: 2)
        try store.save(doc)
        for value in [-1.0, .nan, .infinity] {
            doc.pendingLocalFinalizationFrom = value
            XCTAssertThrowsError(try store.save(doc))
            XCTAssertEqual(try store.load(id: doc.id).pendingLocalFinalizationFrom, 2)
        }
        let file = try store.directory(for: doc.id).appendingPathComponent("recording.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["pendingLocalFinalizationFrom"] = -2
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        XCTAssertThrowsError(try store.load(id: doc.id))
    }
}
