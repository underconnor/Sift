import AVFoundation
import Foundation
import XCTest
import SiftCore
@testable import SiftApp

@MainActor
extension XCTestCase {
    func workspace(for document: RecordingDocument, additional: [RecordingDocument] = [],
                   apiKeyLoader: @escaping () throws -> String? = { nil }) throws -> (WorkspaceModel, LibraryStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootURL: root)
        try store.save(document)
        for other in additional { try store.save(other) }
        let model = WorkspaceModel(library: store, apiKeyLoader: apiKeyLoader)
        model.selection = document.id
        return (model, store)
    }
}

@MainActor
final class WorkspaceModelTests: XCTestCase {
    func testImportTracksWorkCopiesOffMainAndRespectsNavigation() async throws {
        let original = RecordingDocument(title: "Lecture")
        let other = RecordingDocument(title: "Planning")
        let (model, store) = try workspace(for: original, additional: [other])
        let source = store.rootURL.appendingPathComponent("과제 설명.caf")
        try writeHalfSecondTone(to: source)
        let data = try Data(contentsOf: source)
        let folder = RecordingCategory(name: "26수업")
        model.categories = [folder]
        model.filter = .category(folder.id)
        let task = try XCTUnwrap(model.importAudio(from: source) { source, destination in
            XCTAssertFalse(Thread.isMainThread)
            try FileManager.default.copyItem(at: source, to: destination)
        })
        XCTAssertEqual(model.quitWork, .otherWork)
        XCTAssertTrue(model.importingAudio)
        XCTAssertNil(model.importAudio(from: source))
        model.filter = .all
        model.selection = other.id
        model.tab = .notes
        await task.value
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.selection, other.id)
        XCTAssertEqual(model.tab, .notes)
        XCTAssertFalse(model.importingAudio)
        XCTAssertEqual(model.quitWork, .idle)
        let saved = try XCTUnwrap(try store.list().first { $0.title == "과제 설명" })
        XCTAssertEqual(saved.categoryID, folder.id)
        XCTAssertEqual(saved.duration, 0.5, accuracy: 0.001)
        let audio = try XCTUnwrap(saved.audioFiles.first)
        XCTAssertEqual(audio.source, .imported)
        XCTAssertEqual(try Data(contentsOf: store.audioURL(recordingID: saved.id, asset: audio)), data)
        XCTAssertEqual(try Data(contentsOf: source), data)
    }

    func testImportReconcilesRemovedFolderAndRevealsSuccessfulDocument() async throws {
        let (model, store) = try workspace(for: RecordingDocument(title: "Planning"))
        let source = store.rootURL.appendingPathComponent("Study.caf")
        try writeHalfSecondTone(to: source)
        let folder = RecordingCategory(name: "26수업")
        model.categories = [folder]
        model.filter = .category(folder.id)
        model.search = "Planning"
        model.tab = .notes
        let task = try XCTUnwrap(model.importAudio(from: source))
        model.categories = []
        await task.value
        XCTAssertEqual(model.tab, .transcript)
        XCTAssertEqual(model.filter, .all)
        XCTAssertTrue(model.search.isEmpty)
        let selected = try XCTUnwrap(model.selectedDocument)
        XCTAssertEqual(selected.title, "Study")
        XCTAssertNil(try store.load(id: selected.id).categoryID)
        XCTAssertEqual(model.quitWork, .idle)
    }

    func testCancelledImportReleasesQuitGuardAndLeavesSourceAlone() async throws {
        let original = RecordingDocument(title: "Lecture")
        let (model, store) = try workspace(for: original)
        let source = store.rootURL.appendingPathComponent("Cancelled.caf")
        try writeHalfSecondTone(to: source)
        let bytes = try Data(contentsOf: source)
        let task = try XCTUnwrap(model.importAudio(from: source))
        task.cancel()
        await task.value
        XCTAssertEqual(model.quitWork, .idle)
        XCTAssertFalse(model.importingAudio)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try store.list().map(\.id), [original.id])
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testImportFailureRemovesOnlyItsOwnPartialFiles() async throws {
        let original = RecordingDocument(title: "Lecture")
        let (model, store) = try workspace(for: original)
        let source = store.rootURL.appendingPathComponent("Study.caf")
        try writeHalfSecondTone(to: source)
        let data = try Data(contentsOf: source)
        let task = try XCTUnwrap(model.importAudio(from: source) { _, destination in
            try Data([0, 1, 2]).write(to: destination)
            throw CocoaError(.fileWriteOutOfSpace)
        })
        await task.value
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.quitWork, .idle)
        XCTAssertFalse(model.importingAudio)
        XCTAssertEqual(model.selection, original.id)
        let directory = store.rootURL.appendingPathComponent("recordings")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [original.id.uuidString])
        XCTAssertEqual(try Data(contentsOf: source), data)
    }

    func testLiveSnapshotUpdatesCachedRowAndSearchWithoutPersistingEveryPartial() async throws {
        let recording = RecordingDocument(title: "Lecture", status: .recording)
        let other = RecordingDocument(title: "Planning")
        let (model, store) = try workspace(for: recording, additional: [other])
        let caption = TranscriptSegment(start: 0, end: 1, text: "첫 번째 탐색", origin: .live)
        model.recordingID = recording.id
        _ = model.sidebarRows(collapsed: [])
        let first = ContinuousClock.now
        await model.checkpointRecording(recording.id, elapsed: 1, now: first)?.value
        XCTAssertNotNil(model.sidebarCache)
        model.checkpointRecording(recording.id, elapsed: 2, segments: [caption], now: first + .seconds(1))
        let cached = model.sidebarCache?.rows.first { $0.id == .recording(recording.id) }
        XCTAssertEqual(cached?.document?.segments, [caption])
        XCTAssertTrue(try store.load(id: recording.id).segments.isEmpty)
        model.search = "탐색"
        XCTAssertEqual(model.sidebarRows(collapsed: []).compactMap(\.document).map(\.id), [recording.id])
        model.checkpointRecording(recording.id, elapsed: 3, segments: [], now: first + .seconds(2))
        XCTAssertTrue(model.sidebarRows(collapsed: []).isEmpty)
        model.checkpointRecording(recording.id, elapsed: 4, segments: [caption], now: first + .seconds(3))
        XCTAssertEqual(model.sidebarRows(collapsed: []).first?.document?.segments, [caption])
    }

    func testInFlightCheckpointCoalescesDueUpdatesToTheLastSnapshot() async throws {
        let recording = RecordingDocument(title: "Lecture", status: .recording)
        let (model, store) = try workspace(for: recording)
        model.recordingID = recording.id
        let now = ContinuousClock.now
        let running = try XCTUnwrap(model.checkpointRecording(recording.id, elapsed: 0, now: now))
        for t in 4...9 {
            let row = TranscriptSegment(start: 0, end: Double(t), text: "Caption \(t)", origin: .live)
            model.checkpointRecording(recording.id, elapsed: Double(t), segments: [row], now: now + .seconds(t))
        }
        await running.value
        let saved = try store.load(id: recording.id)
        XCTAssertEqual(saved.duration, 9)
        XCTAssertEqual(saved.segments.map(\.text), ["Caption 9"])
        XCTAssertNil(model.checkpointRecording(recording.id, elapsed: 10, now: now + .seconds(10)))
    }

    func testQueuedCheckpointCannotOverwriteFinalOrNewerEdits() async throws {
        let recording = RecordingDocument(title: "Lecture", status: .recording)
        let (model, store) = try workspace(for: recording)
        model.recordingID = recording.id
        let first = ContinuousClock.now
        let partial = TranscriptSegment(start: 0, end: 1, text: "Early", origin: .live)
        let later = TranscriptSegment(start: 0, end: 2, text: "Later", origin: .live)
        let task = try XCTUnwrap(model.checkpointRecording(recording.id, elapsed: 1, segments: [partial], now: first))
        model.checkpointRecording(recording.id, elapsed: 2, segments: [later], flush: true, now: first + .seconds(1))
        XCTAssertTrue(model.patch(id: recording.id) { $0.notes = "Edited in parallel" })
        await task.value
        XCTAssertEqual(try store.load(id: recording.id).segments, [later])
        let pending = try XCTUnwrap(model.checkpointRecording(recording.id, elapsed: 5, now: first + .seconds(4)))
        model.checkpointRecording(recording.id, elapsed: 5.5, segments: [partial], flush: true, now: first + .seconds(5))
        let final = TranscriptSegment(start: 0, end: 6, text: "Final", origin: .live)
        XCTAssertTrue(model.finishRecording(assets: [], duration: 6, segments: [final], failure: nil))
        await pending.value
        let saved = try store.load(id: recording.id)
        XCTAssertEqual(saved.notes, "Edited in parallel")
        XCTAssertEqual(saved.segments, [final])
        XCTAssertEqual(saved.status, .ready)
        XCTAssertEqual(saved.duration, 6)
        XCTAssertNil(model.errorMessage)
    }

    func testLateCheckpointOnlyChangesLiveFieldsAndRejectsClosedRecording() async throws {
        let recording = RecordingDocument(title: "Lecture", status: .recording)
        let (_, store) = try workspace(for: recording)
        let caption = TranscriptSegment(start: 0, end: 4, text: "설명", origin: .live)
        let snapshot = CaptureCheckpoint(id: recording.id, duration: 4, segments: [caption])
        try store.update(id: recording.id) {
            $0.notes = "Unsummarized"
            $0.title = "Custom name"
            $0.titleEditedByUser = true
        }
        try await snapshot.save(in: store)
        let live = try store.load(id: recording.id)
        XCTAssertEqual(live.segments, [caption])
        XCTAssertEqual(live.title, "Custom name")
        XCTAssertEqual(live.notes, "Unsummarized")
        let closed = try store.update(id: recording.id) { $0.status = .ready; $0.duration = 7; $0.segments = [] }
        do {
            try await snapshot.save(in: store)
            XCTFail("A closed recording must reject a superseded checkpoint")
        } catch is CancellationError {}
        XCTAssertEqual(try store.load(id: recording.id), closed)
    }

    func testCaptureCheckpointsAreIsolatedAndKeepLatestCaptionsDuringDiskFailure() async throws {
        let recording = RecordingDocument(title: "Lecture", status: .recording)
        let other = RecordingDocument(title: "Planning", status: .recording)
        let (model, store) = try workspace(for: recording, additional: [other])
        model.recordingID = recording.id
        let first = ContinuousClock.now
        await model.checkpointRecording(recording.id, elapsed: 1, now: first)?.value
        XCTAssertEqual(try store.load(id: recording.id).duration, 1)
        XCTAssertTrue(model.patch(id: other.id) { $0.notes = "Unrelated" })
        await model.checkpointRecording(recording.id, elapsed: 5, now: first + .seconds(4))?.value
        XCTAssertEqual(try store.load(id: recording.id).duration, 5)

        let manifest = try store.directory(for: recording.id).appendingPathComponent("recording.json")
        let existing = try Data(contentsOf: manifest)
        try Data("unavailable".utf8).write(to: manifest, options: .atomic)
        let tail = TranscriptSegment(start: 7, end: 8, text: "Still available", origin: .live)
        let writing = try XCTUnwrap(model.checkpointRecording(recording.id, elapsed: 8, now: first + .seconds(8)))
        model.checkpointRecording(recording.id, elapsed: 9, segments: [tail], flush: true, now: first + .seconds(9))
        await writing.value
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.documents.first { $0.id == recording.id }?.segments, [tail])
        model.errorMessage = nil
        for tick in 1...15 {
            XCTAssertNil(model.checkpointRecording(recording.id, elapsed: 9 + Double(tick) / 4, flush: tick == 1,
                                                    now: first + .seconds(9) + .milliseconds(tick * 250)))
        }
        XCTAssertNil(model.errorMessage, "No retry storm while the file is still inaccessible")
        try existing.write(to: manifest, options: .atomic)
        await model.checkpointRecording(recording.id, elapsed: 13, now: first + .seconds(13))?.value
        let saved = try store.load(id: recording.id)
        XCTAssertEqual(saved.segments, [tail])
        XCTAssertEqual(saved.duration, 13)
        model.recordingID = other.id
        await model.checkpointRecording(other.id, elapsed: 1, now: first + .seconds(14))?.value
        XCTAssertEqual(try store.load(id: other.id).duration, 1)
    }

    func testTranscriptSearchResetsOnlyWhenSelectedRecordingChanges() async throws {
        let first = RecordingDocument(title: "First")
        let second = RecordingDocument(title: "Second")
        let (model, _) = try workspace(for: first, additional: [second])
        model.transcriptSearch = "speaker one"

        model.selection = first.id
        XCTAssertEqual(model.transcriptSearch, "speaker one")
        model.selection = second.id
        XCTAssertTrue(model.transcriptSearch.isEmpty)
        model.transcriptSearch = "speaker two"
        model.selection = nil
        XCTAssertTrue(model.transcriptSearch.isEmpty)
    }

    func testPersistedPatchRunsMutationExactlyOnce() async throws {
        let document = RecordingDocument(title: "Edited recording")
        let (model, store) = try workspace(for: document)
        var callCount = 0

        let saved = model.patch(id: document.id) {
            callCount += 1
            $0.notes = "Edit \(callCount)"
        }

        XCTAssertTrue(saved)
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(try store.load(id: document.id).notes, "Edit 1")
        XCTAssertEqual(model.selectedDocument?.notes, "Edit 1")
    }

    func testCloudActionCanRetrySameRecordingAfterMissingKey() async throws {
        let document = RecordingDocument(title: "Cloud retry")
        var keyRequests = 0
        let (model, store) = try workspace(for: document) {
            keyRequests += 1
            return nil
        }

        model.requestCloudTranscription()
        await model.cloudUsageRefreshTask?.value
        let firstAttempt = try XCTUnwrap(model.launchCloudAction())
        await firstAttempt.value
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(keyRequests, 1)

        model.requestCloudTranscription()
        await model.cloudUsageRefreshTask?.value
        let retry = try XCTUnwrap(model.launchCloudAction(), "A finished task must release its recording for retry.")
        await retry.value
        XCTAssertEqual(keyRequests, 2)
        XCTAssertFalse(model.busyRecordings.contains(document.id))
        XCTAssertEqual(try store.load(id: document.id), document)
    }

    func testCloudConsentDocumentStaysWithOriginalSelection() async throws {
        let requested = RecordingDocument(title: "Request for A")
        let other = RecordingDocument(title: "Selection B")
        let (model, store) = try workspace(for: requested)
        try store.save(other)
        try model.reload()
        model.selection = requested.id

        model.requestCloudTranscription()
        model.selection = other.id

        XCTAssertTrue(model.showCloudConsent)
        XCTAssertEqual(model.selectedDocument?.id, other.id)
        XCTAssertEqual(model.pendingCloudDocument?.id, requested.id)
        XCTAssertEqual(model.pendingCloudDocument?.title, "Request for A")
    }

    func testEarlierCloudLaunchCannotConsumeAnotherRecordingsPendingConsent() async throws {
        let first = RecordingDocument(title: "Approved A")
        let second = RecordingDocument(title: "Unapproved B")
        var keyRequests = 0
        let (model, store) = try workspace(for: first) {
            keyRequests += 1
            return nil
        }
        try store.save(second)
        try model.reload()
        model.selection = first.id
        model.requestCloudTranscription()
        await model.cloudUsageRefreshTask?.value
        let approvedTask = try XCTUnwrap(model.launchCloudAction())

        // Remain on the main actor until both actions have been issued.
        model.selection = second.id
        model.requestCloudTranscription()
        await approvedTask.value

        XCTAssertEqual(keyRequests, 1)
        XCTAssertTrue(model.showCloudConsent)
        XCTAssertEqual(model.pendingCloudDocument?.id, second.id)
        await model.cloudUsageRefreshTask?.value
        let secondTask = try XCTUnwrap(model.launchCloudAction())
        await secondTask.value
        XCTAssertEqual(keyRequests, 2)
    }

    func testStatusPatchMergesNotesAndMetadataFromAnotherWriter() async throws {
        let document = RecordingDocument(title: "Original", status: .processing)
        let (model, store) = try workspace(for: document)
        let otherWriter = try LibraryStore(rootURL: store.rootURL)
        try otherWriter.update(id: document.id) {
            $0.title = "Renamed"
            $0.tags = ["Review"]
            $0.notes = "Keep the external edit."
        }

        model.patch(id: document.id) { $0.status = .ready }

        let saved = try otherWriter.load(id: document.id)
        XCTAssertEqual(saved.status, .ready)
        XCTAssertEqual(saved.title, "Renamed")
        XCTAssertEqual(saved.tags, ["Review"])
        XCTAssertEqual(saved.notes, "Keep the external edit.")
        XCTAssertEqual(model.selectedDocument, saved)
    }

    func testLateCompletionCannotResurrectRecordingDeletedByAnotherWriter() async throws {
        let document = RecordingDocument(title: "Pending summary", status: .processing)
        let (model, store) = try workspace(for: document)
        let otherWriter = try LibraryStore(rootURL: store.rootURL)
        try otherWriter.delete(id: document.id)

        model.patch(id: document.id) {
            $0.status = .ready
            $0.summary = "A delayed response."
        }

        XCTAssertTrue(try otherWriter.list().isEmpty)
        XCTAssertNil(model.selectedDocument)
        XCTAssertFalse(model.visibleDocuments.contains { $0.id == document.id })
    }

    func testPersistedTranscriptPresentsLatestFinalWithUserCorrectionAfterReload() async throws {
        let live = TranscriptSegment(start: 0, end: 2, text: "preliminary", origin: .live)
        let document = RecordingDocument(title: "Transcript", segments: [live])
        let (model, store) = try workspace(for: document)
        let first = TranscriptSegment(start: 0, end: 2, text: "first pass")
        let second = TranscriptSegment(start: 0, end: 2, text: "second pass")
        let additional = TranscriptSegment(start: 2, end: 4, text: "next sentence")
        model.patch(id: document.id) { $0.applyFinalTranscript([first]) }
        model.patch(id: document.id) { $0.applyFinalTranscript([second, additional]) }
        model.patch(id: document.id) { recording in
            do { try recording.editSegment(id: second.id, text: "수정한 문장") }
            catch { XCTFail("Could not edit the current final segment: \(error)") }
        }

        let reopened = WorkspaceModel(library: store)
        reopened.selection = document.id
        let saved = try XCTUnwrap(reopened.selectedDocument)
        XCTAssertEqual(saved.segments.map(\.text), ["preliminary", "first pass", "second pass", "next sentence", "수정한 문장"])
        XCTAssertEqual(saved.displaySegments.map(\.text), ["수정한 문장", "next sentence"])
        reopened.search = "수정한 문장"
        XCTAssertEqual(reopened.visibleDocuments.map(\.id), [document.id])
        reopened.search = "first pass"
        XCTAssertTrue(reopened.visibleDocuments.isEmpty)
    }

    func testBusyDeletionLeavesDocumentAndSelectionUntilWorkFinishes() async throws {
        let document = RecordingDocument(title: "Busy")
        let (model, store) = try workspace(for: document)
        model.busyRecordings.insert(document.id)

        model.deleteRecording(document.id)

        XCTAssertEqual(try store.load(id: document.id).id, document.id)
        XCTAssertEqual(model.selectedDocument?.id, document.id)
        model.busyRecordings.remove(document.id)
        model.deleteRecording(document.id)
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertNil(model.selectedDocument)
    }

    func testNotesEditedDuringProcessingSurviveCompletionFromStaleWorkspace() async throws {
        let document = RecordingDocument(title: "Summary")
        let (worker, store) = try workspace(for: document)
        worker.patch(id: document.id) { $0.status = .processing }
        let editor = WorkspaceModel(library: store)
        editor.patch(id: document.id) { $0.notes = "Recheck the speaker's name." }

        worker.patch(id: document.id) {
            $0.summary = "Two speakers discussed the schedule."
            $0.status = .ready
        }

        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.notes, "Recheck the speaker's name.")
        XCTAssertEqual(saved.summary, "Two speakers discussed the schedule.")
        XCTAssertEqual(saved.status, .ready)
        XCTAssertEqual(worker.selectedDocument, saved)
    }

    func testEditingNotesDuringCaptureKeepsBufferedCaptionsThroughNextCheckpoint() async throws {
        let document = RecordingDocument(title: "Meeting", status: .recording)
        let (model, store) = try workspace(for: document)
        model.recordingID = document.id
        let caption = TranscriptSegment(start: 1, end: 3, text: "안녕하세요", origin: .live)
        model.patch(id: document.id, persist: false) {
            $0.segments = [caption]
            $0.duration = 3
        }
        XCTAssertTrue(try store.load(id: document.id).segments.isEmpty)
        model.patch(id: document.id) { $0.notes = "Review the introduction." }

        model.patch(id: document.id) { $0.duration = 6 }

        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.duration, 6)
        XCTAssertEqual(saved.notes, "Review the introduction.")
        XCTAssertEqual(saved.displaySegments, [caption])
        XCTAssertEqual(model.selectedDocument, saved)
    }

    func testStopDuringStartupKeepsRecordingPendingWithoutTouchingCapture() async throws {
        let document = RecordingDocument(title: "Starting", status: .recording)
        let (model, store) = try workspace(for: document)
        model.recordingID = document.id
        model.startingRecording = true

        await model.stopRecording()

        XCTAssertEqual(model.recordingID, document.id)
        XCTAssertTrue(model.startingRecording)
        XCTAssertFalse(model.stoppingRecording)
        XCTAssertEqual(try store.load(id: document.id), document)
        XCTAssertNil(model.errorMessage)
    }

    func testStoppedRecordingRetainsFinalAudioAndCaptionTailUntilFailedSaveCanRetry() async throws {
        let checkpoint = TranscriptSegment(start: 0, end: 0.2, text: "Checkpoint", origin: .live)
        let tail = TranscriptSegment(start: 0.2, end: 0.5, text: "Final words", origin: .live)
        let document = RecordingDocument(title: "Stopped", duration: 0.2, status: .recording,
                                         segments: [checkpoint], notes: "Preserve notes")
        let (model, store) = try workspace(for: document)
        let previousActiveWork = WorkspaceModel.hasActiveWork
        defer { WorkspaceModel.hasActiveWork = previousActiveWork }
        WorkspaceModel.hasActiveWork = true
        model.recordingID = document.id
        let asset = AudioAsset(relativePath: "microphone.caf", source: .microphone, duration: 0.5)
        let audio = try store.audioURL(recordingID: document.id, asset: asset)
        try writeHalfSecondTone(to: audio)
        let originalBytes = try Data(contentsOf: audio)
        let manifest = try store.directory(for: document.id).appendingPathComponent("recording.json")
        try Data("temporarily unreadable".utf8).write(to: manifest, options: .atomic)

        model.idleSleepActivity = ProcessInfo.processInfo.beginActivity(options: .background, reason: "Sift test fixture")
        defer { model.releaseRecordingActivity() }
        let saved = model.finishRecording(assets: [asset], duration: 0.5, segments: [checkpoint, tail], failure: nil)

        XCTAssertFalse(saved)
        XCTAssertNil(model.idleSleepActivity, "Stopped capture must release its activity even while awaiting a disk retry")
        XCTAssertEqual(model.quitWork, .recording)
        XCTAssertEqual(model.recordingID, document.id)
        XCTAssertTrue(model.recordingNeedsSave)
        XCTAssertTrue(WorkspaceModel.hasActiveWork)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.activityMessage?.contains("저장했습니다") == true)
        try store.save(document)
        await model.stopRecording()

        let recovered = try store.load(id: document.id)
        XCTAssertEqual(recovered.status, .ready)
        XCTAssertEqual(recovered.duration, 0.5, accuracy: 0.001)
        XCTAssertEqual(recovered.segments, [checkpoint, tail])
        XCTAssertEqual(recovered.audioFiles, [asset])
        XCTAssertEqual(recovered.notes, "Preserve notes")
        XCTAssertEqual(try Data(contentsOf: audio), originalBytes)
        XCTAssertNil(model.recordingID)
        XCTAssertFalse(model.recordingNeedsSave)
        XCTAssertFalse(WorkspaceModel.hasActiveWork)
    }

    func testRecoverInterruptedProcessingPreservesSavedWorkWithoutRestartingCloudJob() async throws {
        let original = AudioAsset(relativePath: "microphone.caf", source: .microphone, duration: 0.5)
        let segment = TranscriptSegment(start: 0, end: 0.4, text: "Saved transcript")
        let document = RecordingDocument(title: "Interrupted summary", duration: 0.5, status: .processing,
                                         audioFiles: [original], segments: [segment], summary: "Earlier summary",
                                         notes: "Keep the original note.")
        let (model, store) = try workspace(for: document)
        try writeHalfSecondTone(to: store.audioURL(recordingID: document.id, asset: original))
        var becameBusy = false
        let observation = model.$busyRecordings.sink { if $0.contains(document.id) { becameBusy = true } }
        defer { observation.cancel() }

        await model.recoverInterruptedWork()

        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.status, .ready)
        XCTAssertEqual(saved.audioFiles, [original])
        XCTAssertEqual(saved.segments, [segment])
        XCTAssertEqual(saved.notes, "Keep the original note.")
        XCTAssertEqual(saved.summary, "Earlier summary")
        XCTAssertTrue(try XCTUnwrap(saved.lastError).contains("중단"))
        XCTAssertFalse(becameBusy)
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertEqual(model.selectedDocument, saved)
    }

    func testRecordingSaveCanRetryAfterTemporarilyMissingManifestReturns() async throws {
        let document = RecordingDocument(title: "Disconnected storage", status: .recording)
        let (model, store) = try workspace(for: document)
        let previousActiveWork = WorkspaceModel.hasActiveWork
        defer { WorkspaceModel.hasActiveWork = previousActiveWork }
        WorkspaceModel.hasActiveWork = true
        model.recordingID = document.id
        let asset = AudioAsset(relativePath: "microphone.caf", source: .microphone, duration: 0.5)
        try writeHalfSecondTone(to: store.audioURL(recordingID: document.id, asset: asset))
        let manifest = try store.directory(for: document.id).appendingPathComponent("recording.json")
        let heldManifest = store.rootURL.appendingPathComponent("held.json")
        try FileManager.default.moveItem(at: manifest, to: heldManifest)

        XCTAssertFalse(model.finishRecording(assets: [asset], duration: 0.5, segments: [], failure: "Input disconnected"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifest.path))
        try FileManager.default.moveItem(at: heldManifest, to: manifest)
        await model.stopRecording()

        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.audioFiles, [asset])
        XCTAssertEqual(saved.status, .failed)
        XCTAssertEqual(saved.lastError, "Input disconnected")
        XCTAssertFalse(model.recordingNeedsSave)
        XCTAssertNil(model.recordingID)
    }

    func testRecoverInterruptedRecordingAttachesUnregisteredCAFWithMeasuredDuration() async throws {
        let document = RecordingDocument(title: "Interrupted capture", status: .recording)
        let (model, store) = try workspace(for: document)
        let url = try store.directory(for: document.id).appendingPathComponent("microphone.caf")
        try writeHalfSecondTone(to: url)
        let originalBytes = try Data(contentsOf: url)
        XCTAssertTrue(try store.load(id: document.id).audioFiles.isEmpty)

        await model.recoverInterruptedWork()

        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.status, .ready)
        XCTAssertEqual(saved.duration, 0.5, accuracy: 0.001)
        XCTAssertEqual(saved.audioFiles.count, 1)
        let asset = try XCTUnwrap(saved.audioFiles.first)
        XCTAssertEqual(asset.source, .microphone)
        XCTAssertEqual(asset.relativePath, "microphone.caf")
        XCTAssertEqual(asset.duration, 0.5, accuracy: 0.001)
        XCTAssertEqual(try Data(contentsOf: store.audioURL(recordingID: document.id, asset: asset)), originalBytes)
        XCTAssertTrue(try XCTUnwrap(saved.lastError).contains("중단"))
        XCTAssertEqual(model.selectedDocument, saved)
    }

    private func writeHalfSecondTone(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
        buffer.frameLength = 8_000
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for index in 0..<Int(buffer.frameLength) {
            samples[index] = 0.15 * sin(2 * .pi * 440 * Float(index) / 16_000)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
