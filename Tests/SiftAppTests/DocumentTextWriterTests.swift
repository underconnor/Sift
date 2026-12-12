import Combine
import Foundation
import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class DocumentTextWriterTests: XCTestCase {
    func testSidebarRenameStartsWithPendingHeaderAndPreservesNewerNotesAndSelection() async throws {
        let recording = RecordingDocument(title: "Initial")
        let other = RecordingDocument(title: "Other")
        let (model, store) = try workspace(for: recording, additional: [other])
        let writer = DocumentTextWriter()
        writer.update(\.title, to: "Latest header", id: recording.id, model: model)
        let rename = try XCTUnwrap(writer.beginRename(id: recording.id, model: model))
        XCTAssertEqual(rename.originalTitle, "Latest header")
        model.selection = other.id
        try store.update(id: recording.id) { $0.notes = "Later notes" }

        XCTAssertTrue(writer.rename(rename, to: "  Sidebar title  ", model: model))
        XCTAssertTrue(writer.flushAll(model: model))
        let saved = try store.load(id: recording.id)
        XCTAssertEqual(saved.title, "Sidebar title")
        XCTAssertTrue(saved.titleEditedByUser)
        XCTAssertEqual(saved.notes, "Later notes")
        XCTAssertEqual(try store.load(id: other.id), other)
        XCTAssertEqual(model.selection, other.id)
    }

    func testSidebarRenameRejectsBlankAndConcurrentTitleWithoutWritingOrLosingDrafts() async throws {
        let recording = RecordingDocument(title: "Initial")
        let (model, store) = try workspace(for: recording)
        let writer = DocumentTextWriter()
        let rename = try XCTUnwrap(writer.beginRename(id: recording.id, model: model))
        XCTAssertFalse(writer.rename(rename, to: " \n", model: model))
        XCTAssertEqual(try store.load(id: recording.id), recording)

        let newer = try store.update(id: recording.id) { $0.title = "Later title" }
        XCTAssertFalse(writer.rename(rename, to: "Stale rename", model: model))
        XCTAssertEqual(try store.load(id: recording.id), newer)
        let retry = try XCTUnwrap(writer.beginRename(id: recording.id, model: model))
        XCTAssertEqual(retry.originalTitle, "Later title")
        writer.update(\.title, to: "New header draft", id: recording.id, model: model)
        XCTAssertFalse(writer.rename(retry, to: "Stale again", model: model))
        XCTAssertTrue(writer.flushAll(model: model))
        XCTAssertEqual(try store.load(id: recording.id).title, "New header draft")
    }

    func testSidebarTitleSurvivesAutomaticSummaryTitle() async throws {
        let recording = RecordingDocument(title: "Generated", titleEditedByUser: false)
        let (model, store) = try workspace(for: recording)
        let writer = DocumentTextWriter()
        let rename = try XCTUnwrap(writer.beginRename(id: recording.id, model: model))
        XCTAssertTrue(writer.rename(rename, to: "My title", model: model))
        let summary = SummaryRevision(modelID: "fixture", transcriptFingerprint: "fixture",
                                      content: "Summary", generatedTitle: "Automatic title")
        XCTAssertTrue(model.patch(id: recording.id) { $0.applySummary(summary, replaceTitle: true) })
        let saved = try store.load(id: recording.id)
        XCTAssertEqual(saved.title, "My title")
        XCTAssertEqual(saved.summary, "Summary")
    }

    func testFlushAllSavesPendingCommaSeparatedTagsWithoutClosingEditor() async throws {
        let document = RecordingDocument(title: "Open tag editor", tags: ["Old"])
        let (model, store) = try workspace(for: document)
        let writer = DocumentTextWriter()
        writer.update(\.tags, to: "  회의 자료, , Engineering  , \n 발표  ", id: document.id, model: model)
        XCTAssertEqual(try store.load(id: document.id).tags, ["Old"])

        XCTAssertTrue(writer.flushAll(model: model))

        XCTAssertEqual(try store.load(id: document.id).tags, ["회의 자료", "Engineering", "발표"])
        XCTAssertNil(writer.pending[document.id])
        writer.update(\.tags, to: " ,  ", id: document.id, model: model)
        XCTAssertTrue(writer.flushAll(model: model))
        XCTAssertEqual(try store.load(id: document.id).tags, [])
    }

    func testFailedTagSavePreservesExactDraftForRetryAfterSwitch() async throws {
        let edited = RecordingDocument(title: "Edited recording", tags: ["Original"])
        let other = RecordingDocument(title: "Other", tags: ["Unrelated"])
        let (model, store) = try workspace(for: edited, additional: [other])
        let writer = DocumentTextWriter()
        let raw = "  New label ,    다음, "
        writer.update(\.tags, to: raw, id: edited.id, model: model)
        let manifest = try store.directory(for: edited.id).appendingPathComponent("recording.json")
        try Data("invalid JSON".utf8).write(to: manifest, options: .atomic)
        model.selection = other.id

        writer.flush(edited.id, model: model)
        XCTAssertEqual(writer.pending[edited.id]?.tags, raw)
        XCTAssertFalse(writer.flushAll(model: model))
        try store.save(edited)
        XCTAssertTrue(writer.flushAll(model: model))

        XCTAssertEqual(try store.load(id: edited.id).tags, ["New label", "다음"])
        XCTAssertEqual(try store.load(id: other.id), other)
        XCTAssertNil(writer.pending[edited.id])
    }

    func testDraftRetryReopensRestoredRecordingWithoutRecreatingMissingManifest() async throws {
        let missing = RecordingDocument(title: "Temporarily missing", notes: "Old note")
        let selected = RecordingDocument(title: "Current selection")
        let (model, store) = try workspace(for: selected, additional: [missing])
        let writer = DocumentTextWriter()
        writer.update(\.notes, to: "Edited before storage disconnected", id: missing.id, model: model)
        let manifest = try store.directory(for: missing.id).appendingPathComponent("recording.json")
        let heldManifest = store.rootURL.appendingPathComponent("held.json")
        try FileManager.default.moveItem(at: manifest, to: heldManifest)

        XCTAssertFalse(writer.flushAll(model: model))
        XCTAssertFalse(model.documents.contains { $0.id == missing.id })
        XCTAssertFalse(writer.flushAll(model: model))
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifest.path))
        XCTAssertEqual(writer.pending[missing.id]?.notes, "Edited before storage disconnected")
        try FileManager.default.moveItem(at: heldManifest, to: manifest)
        try store.update(id: missing.id) { $0.title = "Recovered title" }

        XCTAssertTrue(writer.flushAll(model: model))
        let saved = try store.load(id: missing.id)
        XCTAssertEqual(saved.title, "Recovered title")
        XCTAssertEqual(saved.notes, "Edited before storage disconnected")
        XCTAssertEqual(model.documents.first { $0.id == missing.id }, saved)
        XCTAssertEqual(model.selectedDocument, selected)
        XCTAssertNil(writer.pending[missing.id])
    }

    func testRapidTitleAndNoteChangesPublishOneCombinedSave() async throws {
        let document = RecordingDocument(title: "Initial", notes: "Before")
        let (model, store) = try workspace(for: document)
        let writer = DocumentTextWriter()
        let committed = expectation(description: "The debounced edit appears in the workspace")
        var publishedTitles: [String] = []
        var publishedNotes: [String] = []
        let observation = model.$documents.dropFirst().sink { documents in
            guard let saved = documents.first(where: { $0.id == document.id }) else { return }
            publishedTitles.append(saved.title)
            publishedNotes.append(saved.notes)
            if saved.title == "Final title", saved.notes == "Final note" { committed.fulfill() }
        }
        defer { observation.cancel() }

        writer.update(\.notes, to: "Intermediate", id: document.id, model: model)
        writer.update(\.title, to: "Title", id: document.id, model: model)
        writer.update(\.notes, to: "Final note", id: document.id, model: model)
        writer.update(\.title, to: "Final title", id: document.id, model: model)
        XCTAssertEqual(try store.load(id: document.id), document)
        await fulfillment(of: [committed], timeout: 4)

        XCTAssertEqual(publishedTitles, ["Final title"])
        XCTAssertEqual(publishedNotes, ["Final note"])
        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.title, "Final title")
        XCTAssertEqual(saved.notes, "Final note")
        XCTAssertNil(writer.pending[document.id])
    }

    func testLeavingDocumentFlushesOutgoingDraftAfterSelectionHasChanged() async throws {
        let first = RecordingDocument(title: "Outgoing", notes: "Old note")
        let next = RecordingDocument(title: "Incoming", notes: "Unrelated note")
        let (model, store) = try workspace(for: first, additional: [next])
        let writer = DocumentTextWriter()
        writer.update(\.notes, to: "Last edit before switching", id: first.id, model: model)
        model.selection = next.id

        writer.flush(first.id, model: model)

        XCTAssertEqual(try store.load(id: first.id).notes, "Last edit before switching")
        XCTAssertEqual(try store.load(id: next.id), next)
        XCTAssertEqual(model.selectedDocument, next)
        XCTAssertNil(writer.pending[first.id])
    }

    func testFailedSaveRetainsDraftUntilStorageIsRepairedAndRetried() async throws {
        let document = RecordingDocument(title: "Unreadable manifest", notes: "Last saved")
        let (model, store) = try workspace(for: document)
        let writer = DocumentTextWriter()
        writer.update(\.title, to: "Recovered title", id: document.id, model: model)
        writer.update(\.notes, to: "Keep my draft", id: document.id, model: model)
        let manifest = try store.directory(for: document.id).appendingPathComponent("recording.json")
        try Data("invalid JSON".utf8).write(to: manifest, options: .atomic)

        writer.flush(document.id, model: model)

        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(writer.pending[document.id]?.title, "Recovered title")
        XCTAssertEqual(writer.pending[document.id]?.notes, "Keep my draft")
        XCTAssertEqual(model.selectedDocument?.notes, "Last saved")
        try store.save(document)
        writer.flush(document.id, model: model)
        let recovered = try store.load(id: document.id)
        XCTAssertEqual(recovered.title, "Recovered title")
        XCTAssertEqual(recovered.notes, "Keep my draft")
        XCTAssertNil(writer.pending[document.id])
    }

    func testInterleavedRecordingDraftsCommitIndependently() async throws {
        let first = RecordingDocument(title: "A", notes: "Original A")
        let second = RecordingDocument(title: "B", notes: "Original B")
        let (model, store) = try workspace(for: first, additional: [second])
        let writer = DocumentTextWriter()
        writer.update(\.notes, to: "A only", id: first.id, model: model)
        writer.update(\.notes, to: "", id: second.id, model: model)
        writer.update(\.title, to: "Renamed A", id: first.id, model: model)

        writer.flush(second.id, model: model)

        let savedSecond = try store.load(id: second.id)
        XCTAssertEqual(savedSecond.title, "B")
        XCTAssertEqual(savedSecond.notes, "")
        XCTAssertEqual(try store.load(id: first.id), first)
        XCTAssertEqual(writer.pending[first.id]?.title, "Renamed A")
        writer.flush(first.id, model: model)
        let savedFirst = try store.load(id: first.id)
        XCTAssertEqual(savedFirst.title, "Renamed A")
        XCTAssertEqual(savedFirst.notes, "A only")
        XCTAssertEqual(try store.load(id: second.id), savedSecond)
        XCTAssertTrue(writer.pending.isEmpty)
    }

    func testFlushAllSavesHealthyDraftAndRetriesFailedDraftFromAnotherRecording() async throws {
        let damaged = RecordingDocument(title: "Unavailable document")
        let healthy = RecordingDocument(title: "Current document")
        let (model, store) = try workspace(for: healthy, additional: [damaged])
        let writer = DocumentTextWriter()
        writer.update(\.notes, to: "Pending earlier edit", id: damaged.id, model: model)
        writer.update(\.notes, to: "Save before quitting", id: healthy.id, model: model)
        let brokenManifest = try store.directory(for: damaged.id).appendingPathComponent("recording.json")
        try Data("invalid JSON".utf8).write(to: brokenManifest, options: .atomic)

        XCTAssertFalse(writer.flushAll(model: model))

        let savedHealthy = try store.load(id: healthy.id)
        XCTAssertEqual(savedHealthy.notes, "Save before quitting")
        XCTAssertEqual(Set(writer.pending.keys), [damaged.id])
        XCTAssertEqual(writer.pending[damaged.id]?.notes, "Pending earlier edit")

        try store.save(damaged)
        XCTAssertTrue(writer.flushAll(model: model))
        XCTAssertTrue(writer.pending.isEmpty)
        XCTAssertEqual(try store.load(id: damaged.id).notes, "Pending earlier edit")
        XCTAssertEqual(try store.load(id: healthy.id), savedHealthy)
    }
}
