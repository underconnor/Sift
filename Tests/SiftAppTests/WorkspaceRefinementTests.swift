import Foundation
import XCTest
import SiftCore
@testable import SiftApp

@MainActor
final class WorkspaceRefinementTests: XCTestCase {
    func testSearchFindsPreservedCorrectionAfterTimingChangesWithAndWithoutIndex() async throws {
        let original = TranscriptSegment(start: 0, end: 2, text: "Original words")
        var document = RecordingDocument(title: "Corrected recording", segments: [original])
        try document.editSegment(id: original.id, text: "luminescent memo correction")
        document.applyFinalTranscript([.init(start: 100, end: 102, text: "New machine words")])
        XCTAssertEqual(document.unmatchedEdits.count, 1)
        let (model, _) = try workspace(for: document)
        let fallback = await model.findRecordings("luminescent")
        XCTAssertEqual(fallback.first?.id, document.id)
        XCTAssertEqual(fallback.first?.time, 0)
        model.rebuildSearchIndex()
        await model.searchIndexOperation?.value
        let indexed = await model.findRecordings("luminescent")
        XCTAssertEqual(indexed.first?.id, document.id)
        XCTAssertEqual(indexed.first?.field, "transcript")
    }

    func testCommandSearchFindsLiveTextBeforeIndexCheckpointAndClearsWithoutDeletingDocuments() async throws {
        let row = TranscriptSegment(start: 13, end: 16, text: "금요일 검토회의", origin: .live)
        let document = RecordingDocument(title: "Meeting", segments: [row])
        let (model, store) = try workspace(for: document)
        model.rebuildSearchIndex()
        await model.searchIndexOperation?.value
        XCTAssertTrue(model.searchIndexStatistics?.isReady == true)
        let indexed = await model.findRecordings("금요일")
        XCTAssertEqual(indexed.first?.time, 13)
        model.recordingID = document.id
        model.patch(id: document.id, persist: false) { $0.segments[0].text = "새로운 실시간 발언 alpha planning march" }
        let live = await model.findRecordings("실시간")
        XCTAssertEqual(live.first?.id, document.id)
        let combined = await model.findRecordings("alpha march")
        XCTAssertEqual(combined.first?.id, document.id)
        let stale = await model.findRecordings("금요일")
        XCTAssertTrue(stale.isEmpty)
        model.clearSearchIndex()
        await model.searchIndexOperation?.value
        XCTAssertFalse(model.searchIndexStatistics?.isReady ?? true)
        XCTAssertEqual(try store.load(id: document.id), document)
        let afterClear = await model.findRecordings("실시간")
        XCTAssertEqual(afterClear.first?.id, document.id)
        model.recordingID = nil
    }

    func testSearchKeepsLateEditsAndRemovesDeletedDocumentsAfterRebuild() async throws {
        let first = RecordingDocument(title: "First", notes: "original memo")
        let second = RecordingDocument(title: "Second", notes: "delete this memo")
        let (model, _) = try workspace(for: first, additional: [second])
        model.rebuildSearchIndex()
        model.patch(id: first.id) { $0.notes = "changed memo" }
        model.deleteRecording(second.id)
        await model.searchIndexOperation?.value
        await model.searchIndexUpdateTask?.value
        let changed = await model.findRecordings("changed")
        XCTAssertEqual(changed.map(\.id), [first.id])
        let original = await model.findRecordings("original")
        XCTAssertTrue(original.isEmpty)
        let deleted = await model.findRecordings("delete this")
        XCTAssertTrue(deleted.isEmpty)
        model.clearSearchIndex()
        await model.searchIndexOperation?.value
    }

    func testCloudResultRetryNeverUploadsAndPreservesUserEdits() async throws {
        let original = TranscriptSegment(start: 0, end: 2, text: "Old speech")
        let incoming = TranscriptSegment(start: 0, end: 2, text: "Recognized speech")
        let reference = TranscriptSegment(start: 0, end: 2, text: "Reviewed terminology")
        let document = RecordingDocument(title: "Keep my title", segments: [original], notes: "Keep my notes", contextualSegments: [reference])
        let (model, store) = try workspace(for: document, apiKeyLoader: { XCTFail("Saving a received result must not request a key"); return nil })
        model.pendingCloudSaves[document.id] = .transcript(presetID: "nova-3", segments: [incoming], contextual: [], warnings: [], partial: false)
        let manifest = try store.directory(for: document.id).appendingPathComponent("recording.json")
        let held = manifest.appendingPathExtension("held")
        try FileManager.default.moveItem(at: manifest, to: held)
        model.retryCloudSave(id: document.id)
        XCTAssertNotNil(model.pendingCloudSaves[document.id])
        XCTAssertEqual(model.quitWork, .otherWork)
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifest.path))
        try FileManager.default.moveItem(at: held, to: manifest)
        model.retryCloudSave(id: document.id)
        XCTAssertNil(model.pendingCloudSaves[document.id])
        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.displaySegments.map(\.text), [incoming.text])
        XCTAssertEqual(saved.segments.first?.text, original.text)
        XCTAssertEqual(saved.notes, document.notes)
        XCTAssertEqual(saved.title, document.title)
        XCTAssertEqual(saved.modelID, "nova-3")
        XCTAssertEqual(saved.contextualSegments, [reference])
        model.retryCloudSave(id: document.id)
        XCTAssertEqual(try store.load(id: document.id).segments.count, saved.segments.count)
    }

    func testPartialCloudPassPreservesCompleteDisplayedTranscriptAndUserEdits() async throws {
        let first = TranscriptSegment(start: 0, end: 10, text: "Beginning")
        let tail = TranscriptSegment(start: 90, end: 100, text: "Important ending")
        var document = RecordingDocument(title: "Complete recording", segments: [first, tail])
        try document.editSegment(id: tail.id, text: "My corrected ending")
        let (model, store) = try workspace(for: document)
        let partial = TranscriptSegment(start: 0, end: 10, text: "New beginning")
        model.pendingCloudSaves[document.id] = .transcript(presetID: "nova-3", segments: [partial], contextual: [], warnings: ["Second chunk failed"], partial: true)
        model.retryCloudSave(id: document.id)
        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.displaySegments.map(\.text), ["Beginning", "My corrected ending"])
        XCTAssertTrue(saved.segments.contains { $0.text == "New beginning" })
        XCTAssertTrue(saved.exportTranscript().contains("My corrected ending"))
        XCTAssertEqual(saved.status, .failed)
    }

    func testPartialReferencePassKeepsCompleteReviewAndPersistsPartialHistory() async throws {
        let beginning = TranscriptSegment(start: 0, end: 10, text: "Original term")
        let ending = TranscriptSegment(start: 90, end: 100, text: "Later reviewed term")
        let partial = TranscriptSegment(start: 0, end: 10, text: "New partial term")
        let document = RecordingDocument(title: "Reference history", contextualSegments: [beginning, ending])
        let (model, store) = try workspace(for: document)
        model.pendingCloudSaves[document.id] = .transcript(presetID: "gpt-transcribe", segments: [], contextual: [partial], warnings: [], partial: true)
        model.retryCloudSave(id: document.id)
        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.contextualSegments, [beginning, ending])
        XCTAssertEqual(saved.contextualHistory, [[partial]])
        var next = saved
        next.applyContextualTranscript([partial, ending])
        try store.save(next)
        XCTAssertEqual(try store.load(id: document.id).contextualHistory, [[partial], [beginning, ending]])
    }

    func testCloudSummaryRetryPreservesNavigationAndTitleAndSavesWarning() async throws {
        let doc = RecordingDocument(title: "My title", notes: "My notes", titleEditedByUser: true)
        let other = RecordingDocument(title: "Other document")
        let (model, store) = try workspace(for: doc, additional: [other])
        let revision = SummaryRevision(modelID: "fixture", transcriptFingerprint: WorkspaceModel.transcriptFingerprint(doc), content: "Summary", generatedTitle: "Generated")
        let navigation = model.documentNavigationID
        model.pendingCloudSaves[doc.id] = .summary(revision, replaceTitle: true, navigationID: navigation, warnings: ["Usage settlement pending"])
        model.selection = other.id
        model.tab = .notes
        model.retryCloudSave(id: doc.id)
        XCTAssertEqual(model.selection, other.id)
        XCTAssertEqual(model.tab, .notes)
        let saved = try store.load(id: doc.id)
        XCTAssertEqual(saved.title, "My title")
        XCTAssertEqual(saved.notes, "My notes")
        XCTAssertEqual(saved.summaryRevisions, [revision])
        XCTAssertTrue(saved.transcriptionWarnings.contains("Usage settlement pending"))
        XCTAssertNil(model.pendingCloudSaves[doc.id])
    }

    func testConsentUsesSelectedProviderAndCancellingDoesNotRewriteDocumentModel() async throws {
        let document = RecordingDocument(title: "Synthetic consent")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootURL: root)
        try store.save(document)
        var requests: [CloudProvider] = []
        let model = WorkspaceModel(library: store, providerKeyLoader: { requests.append($0); return nil })
        model.selection = document.id
        model.requestCloudTranscription()
        model.pendingCloudPresetID = "nova-3"
        model.dismissCloudConsent()
        XCTAssertEqual(try store.load(id: document.id), document)
        model.requestCloudTranscription()
        model.pendingCloudPresetID = "nova-3"
        XCTAssertNil(model.launchCloudAction(), "Consent must wait for the current ledger snapshot")
        await model.cloudUsageRefreshTask?.value
        let task = try XCTUnwrap(model.launchCloudAction())
        await task.value
        XCTAssertEqual(requests, [.deepgram])
        XCTAssertEqual(try store.load(id: document.id), document)
    }

    func testDiscardingUnsavedCloudResultAfterExternalDeletionUnblocksQuit() async throws {
        let document = RecordingDocument(title: "Deleted externally")
        let (model, store) = try workspace(for: document)
        model.pendingCloudSaves[document.id] = .transcript(presetID: "nova-3", segments: [], contextual: [], warnings: [], partial: true)
        try store.delete(id: document.id)
        model.retryCloudSave(id: document.id)
        XCTAssertEqual(model.quitWork, .otherWork)
        model.discardCloudResult(id: document.id)
        XCTAssertEqual(model.quitWork, .idle)
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testCategoryRenameKeepsIdentityAndDocumentAssignments() async throws {
        let (model, store) = try workspace(for: RecordingDocument(title: "Categorized"))
        model.addCategory(name: "Before")
        let category = try XCTUnwrap(model.categories.first)
        let id = try XCTUnwrap(model.selectedDocument?.id)
        model.patch(id: id) { $0.categoryID = category.id }
        XCTAssertTrue(model.renameCategory(id: category.id, name: " After "))
        XCTAssertEqual(try store.categories().first?.name, "After")
        XCTAssertEqual(try store.load(id: id).categoryID, category.id)
        XCTAssertFalse(model.renameCategory(id: category.id, name: "   "))
        XCTAssertEqual(try store.categories().first?.name, "After")
    }
}
