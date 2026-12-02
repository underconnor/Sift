import Foundation
import XCTest
@testable import SiftCore

class StoreFixture: XCTestCase {
    var temporary: URL!
    var store: LibraryStore!

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        store = try LibraryStore(rootURL: temporary.appendingPathComponent("Sift"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: temporary)
    }
}

final class LibraryStoreTests: StoreFixture {
    func testRoundTripSearchAndDeleteKeepAudioAttachmentsNotesAndProvenanceIndependent() throws {
        let category = RecordingCategory(name: "Lab", color: "#123456")
        let live = TranscriptSegment(start: 1, end: 2.5, text: "original preview", origin: .live)
        let final = TranscriptSegment(start: 1, end: 2.5, speakerName: "Ada", text: "final wording")
        let asset = AudioAsset(relativePath: "audio/mic.wav", source: .microphone)
        let ref = ReferenceAttachment(filename: "terms.txt", relativePath: "refs/terms.txt", extractedText: "reference only")
        var doc = RecordingDocument(title: "Café", categoryID: category.id, tags: ["리뷰"], audioFiles: [asset],
                                    segments: [live, final], summary: "Abstract", notes: "margin note", attachments: [ref])
        try doc.editSegment(id: final.id, text: "corrected wording")
        try doc.editSegment(id: try XCTUnwrap(doc.displaySegments.first?.id), text: "second correction")
        try store.saveCategories([category])
        try store.save(doc)
        let directory = try store.directory(for: doc.id)
        XCTAssertEqual(directory.lastPathComponent, doc.id.uuidString)
        XCTAssertEqual(directory.deletingLastPathComponent().lastPathComponent, "recordings")
        let file = try store.audioURL(recordingID: doc.id, asset: asset)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1,2,3]).write(to: file)
        let reopened = try LibraryStore(rootURL: store.rootURL)
        let saved = try reopened.load(id: doc.id)
        XCTAssertEqual(saved, doc)
        XCTAssertEqual(try reopened.categories(), [category])
        XCTAssertEqual(saved.segments.map(\.text), ["original preview", "final wording", "corrected wording", "second correction"])
        XCTAssertEqual(saved.displaySegments.map(\.text), ["second correction"])
        XCTAssertEqual(saved.displaySegments.first?.speakerName, "Ada")
        XCTAssertTrue(saved.exportTranscript().contains("second correction"))
        XCTAssertFalse(saved.exportTranscript().contains("reference only"))
        XCTAssertEqual(try reopened.list().map(\.id), [doc.id])
        for query in ["CAFE", "리뷰", "MARGIN", "Abstract", "original preview", "second correction"] {
            XCTAssertEqual(try reopened.search(query).map(\.id), [doc.id], query)
        }
        XCTAssertEqual(try reopened.search("absent").count, 0)
        XCTAssertEqual(try Data(contentsOf: reopened.audioURL(recordingID: doc.id, asset: asset)), Data([1,2,3]))
        try reopened.delete(id: doc.id)
        XCTAssertEqual(try reopened.list().count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testEditingLiveSpeechSurvivesCloudFinalizationAndRetry() throws {
        let live = TranscriptSegment(start: 0, end: 2, text: "live", origin: .live)
        var doc = RecordingDocument(title: "Lineage", segments: [live], notes: "manual")
        try doc.editSegment(id: live.id, text: "user correction")
        doc.applyFinalTranscript([TranscriptSegment(start: 0, end: 2, text: "cloud one")])
        doc.applyFinalTranscript([TranscriptSegment(start: 0, end: 2, text: "cloud two")])
        XCTAssertEqual(doc.segments.map(\.text), ["live", "user correction", "cloud one", "cloud two"])
        XCTAssertEqual(doc.notes, "manual")
        XCTAssertTrue(doc.displaySegments.contains { $0.text == "user correction" })
        XCTAssertFalse(doc.displaySegments.contains { $0.text == "cloud one" })
        XCTAssertEqual(doc.displaySegments.map(\.text), ["user correction"])
        doc.applyFinalTranscript([TranscriptSegment(start: 0, end: 1, text: "new first"), TranscriptSegment(start: 1, end: 2, text: "new second")])
        XCTAssertEqual(doc.displaySegments.map(\.text), ["new first", "new second"])
        XCTAssertEqual(doc.unmatchedEdits.map(\.text), ["user correction"])
        XCTAssertFalse(doc.exportTranscript().contains("user correction"))
    }

    func testAlternativeTranscriptionRoundTripAndPreexistingManifests() throws {
        var doc = RecordingDocument(title: "Alternatives", segments: [TranscriptSegment(start: 0, end: 2, text: "canonical")])
        doc.contextualSegments = [TranscriptSegment(start: 0, end: 1, text: "alternate")]
        doc.transcriptionWarnings = ["Reference context was supplied"]
        try store.save(doc)
        XCTAssertEqual(try store.load(id: doc.id), doc)
        XCTAssertFalse(doc.exportTranscript().contains("alternate"))
        let manifest = try store.directory(for: doc.id).appendingPathComponent("recording.json")
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        old.removeValue(forKey: "contextualSegments")
        old.removeValue(forKey: "transcriptionWarnings")
        try JSONSerialization.data(withJSONObject: old).write(to: manifest)
        let reloaded = try store.load(id: doc.id)
        XCTAssertEqual(reloaded.contextualSegments, [])
        XCTAssertEqual(reloaded.transcriptionWarnings, [])
        XCTAssertEqual(reloaded.displaySegments.map(\.text), ["canonical"])
    }

    func testRecoveryDiscoversOnlyUnregisteredCaptureOutputsAndDoesNotChangeManifest() throws {
        let asset = AudioAsset(relativePath: "microphone.wav", source: .microphone)
        let doc = RecordingDocument(title: "Interrupted", status: .recording, audioFiles: [asset])
        try store.save(doc)
        let directory = try store.directory(for: doc.id)
        let manifest = directory.appendingPathComponent("recording.json")
        let before = try Data(contentsOf: manifest)
        let recovered = "microphone-\(UUID()).caf"
        for file in ["microphone.wav", recovered, "system.wav", "system.caf", "slides.wav", "microphone-fake.wav"] {
            try Data([1, 2, 3]).write(to: directory.appendingPathComponent(file))
        }
        try Data().write(to: directory.appendingPathComponent("mixed.m4a"))
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("system-\(UUID()).wav"), withDestinationURL: manifest)
        let candidates = try store.captureRecoveryCandidates(id: doc.id)
        XCTAssertEqual(Set(candidates.map(\.relativePath)), [recovered, "system.wav", "system.caf"])
        XCTAssertEqual(candidates.first { $0.relativePath == "system.wav" }?.source, .system)
        XCTAssertEqual(try Data(contentsOf: manifest), before)
    }

    func testFailureDoesNotReplaceLastValidDocumentOrCreatePhantomOnRead() throws {
        var doc = RecordingDocument(title: "before")
        try store.save(doc)
        doc.title = "discard me"
        doc.duration = .nan
        XCTAssertThrowsError(try store.save(doc))
        XCTAssertEqual(try store.load(id: doc.id).title, "before")
        let missing = UUID()
        XCTAssertThrowsError(try store.load(id: missing))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.rootURL.appendingPathComponent("recordings/\(missing)").path))
        _ = try store.directory(for: UUID()) // capture preparation is not a saved recording
        XCTAssertEqual(try store.list().map(\.id), [doc.id])
    }

    func testCorruptManifestIsReportedAlongsideReadableRecordingsAndPreservedForRecovery() throws {
        let healthy = RecordingDocument(title: "Still readable")
        let broken = RecordingDocument(title: "Broken")
        try store.save(healthy)
        try store.save(broken)
        let manifest = try store.directory(for: broken.id).appendingPathComponent("recording.json")
        let invalid = Data("invalid document".utf8)
        try invalid.write(to: manifest)
        let listing = try store.listWithWarnings()
        XCTAssertEqual(listing.documents.map(\.id), [healthy.id])
        XCTAssertEqual(listing.warnings.count, 1)
        XCTAssertTrue(listing.warnings[0].contains(broken.id.uuidString))
        XCTAssertEqual(try store.list().map(\.id), [healthy.id])
        XCTAssertThrowsError(try store.load(id: broken.id))
        XCTAssertEqual(try Data(contentsOf: manifest), invalid)
    }

    func testManifestPathsAreValidatedBeforeRecordingIsLoadedOrListed() throws {
        let healthy = RecordingDocument(title: "Healthy")
        let badAudio = RecordingDocument(title: "Invalid audio", audioFiles: [
            AudioAsset(relativePath: "../other/track.caf", source: .system)
        ])
        let badReference = RecordingDocument(title: "Invalid reference", attachments: [
            ReferenceAttachment(filename: "notes.txt", relativePath: "recording.json")
        ])
        try store.save(healthy)
        for document in [badAudio, badReference] {
            let manifest = try store.directory(for: document.id).appendingPathComponent("recording.json")
            try LibraryStore.encoder().encode(document).write(to: manifest)
            XCTAssertThrowsError(try store.load(id: document.id)) { error in
                guard case LibraryError.unsafePath = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
        let listing = try store.listWithWarnings()
        XCTAssertEqual(listing.documents.map(\.id), [healthy.id])
        XCTAssertEqual(listing.warnings.count, 2)
        for id in [badAudio.id, badReference.id] {
            XCTAssertTrue(listing.warnings.contains { $0.contains(id.uuidString) })
        }
    }

    func testUntrustedPathsAndSymlinksCannotRedirectStorageOrAudio() throws {
        var doc = RecordingDocument(title: "Containment")
        try store.save(doc)
        let dir = try store.directory(for: doc.id)
        let outside = temporary.appendingPathComponent("private")
        try Data([9]).write(to: outside)
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let dangling = dir.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: temporary.appendingPathComponent("missing"))
        for path in ["../private", "/etc/hosts", "", "a/../b", "link", "dangling", "link/nested", "recording.json", "RECORDING.JSON",
                     "missing/" + String(repeating: "a", count: 4096)] {
            let asset = AudioAsset(relativePath: path, source: .imported)
            XCTAssertThrowsError(try store.audioURL(recordingID: doc.id, asset: asset), path)
            doc.audioFiles = [asset]
            XCTAssertThrowsError(try store.save(doc), path)
        }
        let manifest = dir.appendingPathComponent("recording.json")
        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.createSymbolicLink(at: manifest, withDestinationURL: outside)
        XCTAssertThrowsError(try store.load(id: doc.id))
        XCTAssertThrowsError(try store.save(RecordingDocument(id: doc.id, title: "replacement")))
        XCTAssertEqual(try Data(contentsOf: outside), Data([9]))
        let otherID = UUID()
        try FileManager.default.createSymbolicLink(at: dir.deletingLastPathComponent().appendingPathComponent(otherID.uuidString), withDestinationURL: temporary)
        XCTAssertThrowsError(try store.directory(for: otherID))
        XCTAssertThrowsError(try store.delete(id: otherID))
        XCTAssertEqual(try Data(contentsOf: outside), Data([9]))
    }

    func testInterruptedDeletionCanBeRetriedWithoutExposingAPartiallyDeletedRecording() throws {
        if geteuid() == 0 { throw XCTSkip("Directory permissions cannot simulate cleanup failure as root.") }
        let doc = RecordingDocument(title: "Removable")
        try store.save(doc)
        let dir = try store.directory(for: doc.id)
        let locked = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        try Data([1]).write(to: locked.appendingPathComponent("asset.wav"))
        let descriptor = open(locked.path, O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { _ = fchmod(descriptor, 0o700); close(descriptor) }
        XCTAssertEqual(fchmod(descriptor, 0o500), 0)
        XCTAssertThrowsError(try store.delete(id: doc.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertEqual(try store.list(), [])
        XCTAssertEqual(fchmod(descriptor, 0o700), 0)
        try store.delete(id: doc.id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.deletingLastPathComponent().path), [])
    }

    func testUpdatesFromIndependentStoreInstancesDoNotLoseUnrelatedChanges() throws {
        let doc = RecordingDocument(title: "Concurrent")
        try store.save(doc)
        let root = store.rootURL
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        for index in 0..<12 {
            queue.addOperation {
                do {
                    try LibraryStore(rootURL: root).update(id: doc.id) { $0.tags.append(String(index)) }
                } catch { XCTFail(String(describing: error)) }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        XCTAssertEqual(Set(try store.load(id: doc.id).tags), Set((0..<12).map(String.init)))
    }
}
