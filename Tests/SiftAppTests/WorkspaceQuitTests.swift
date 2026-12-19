import Combine
import Foundation
import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class WorkspaceQuitTests: XCTestCase {
    func testCancelAndQuitWaitsForLocalTailAndSavesPendingEdits() async throws {
        let assets = [AudioSource.microphone, .system].map { source in
            AudioAsset(relativePath: "\(source.rawValue).caf", source: source, duration: 3)
        }
        let document = RecordingDocument(title: "Two originals", audioFiles: assets, pendingLocalFinalizationFrom: 1.25)
        let (model, store) = try workspace(document)
        let writer = DocumentTextWriter()
        writer.update(\.notes, to: "Edited before quitting", id: document.id, model: model)
        model.resumeLocalFinalization(id: document.id)
        XCTAssertEqual(model.quitWork, .localProcessing)
        let observation = model.$busyRecordings.dropFirst().filter(\.isEmpty).sink { _ in
            writer.update(\.tags, to: "Saved during cleanup", id: document.id, model: model)
        }
        defer { observation.cancel() }

        let mayQuit = await model.cancelLocalWorkForQuit(writer: writer)

        XCTAssertTrue(mayQuit)
        XCTAssertEqual(model.quitWork, .idle)
        XCTAssertFalse(model.isLocalProcessing(document.id))
        let saved = try store.load(id: document.id)
        XCTAssertEqual(saved.localFinalizationIssue, .cancelled)
        XCTAssertEqual(saved.pendingLocalFinalizationFrom, 1.25)
        XCTAssertEqual(saved.notes, "Edited before quitting")
        XCTAssertEqual(saved.tags, ["Saved during cleanup"])
        XCTAssertEqual(saved.audioFiles, assets)
    }

    func testProtectedWorkCannotBeCancelledByQuit() async throws {
        let document = RecordingDocument(title: "Protected")
        let (model, _) = try workspace(document)
        let writer = DocumentTextWriter()
        model.startingRecording = true
        XCTAssertEqual(model.quitWork, .recording)
        model.startingRecording = false
        model.recordingID = document.id
        let recordingMayQuit = await model.cancelLocalWorkForQuit(writer: writer)
        XCTAssertFalse(recordingMayQuit)
        model.recordingID = nil
        model.stoppingRecording = true
        XCTAssertEqual(model.quitWork, .recording)
        model.stoppingRecording = false

        model.selection = document.id
        model.requestCloudTranscription()
        await model.cloudUsageRefreshTask?.value
        let cloud = try XCTUnwrap(model.launchCloudAction())
        XCTAssertTrue(model.busyRecordings.isEmpty)
        XCTAssertEqual(model.quitWork, .otherWork)
        let cloudMayQuit = await model.cancelLocalWorkForQuit(writer: writer)
        XCTAssertFalse(cloudMayQuit)
        XCTAssertFalse(cloud.isCancelled)
        await cloud.value
        model.referenceWork.insert(document.id)
        XCTAssertEqual(model.quitWork, .otherWork)
        model.referenceWork.remove(document.id)
        XCTAssertEqual(model.quitWork, .idle)
    }

    func testSaveFailureKeepsDraftAndDeclinesQuit() async throws {
        let document = RecordingDocument(title: "Draft")
        let (model, store) = try workspace(document)
        let writer = DocumentTextWriter()
        writer.update(\.notes, to: "Uncommitted", id: document.id, model: model)
        let manifest = try store.directory(for: document.id).appendingPathComponent("recording.json")
        try Data("bad JSON".utf8).write(to: manifest, options: .atomic)

        let mayQuit = await model.cancelLocalWorkForQuit(writer: writer)

        XCTAssertFalse(mayQuit)
        XCTAssertEqual(writer.pending[document.id]?.notes, "Uncommitted")
    }

    func testQuitIsDeclinedIfCaptureStartsDuringCancellation() async throws {
        let document = RecordingDocument(title: "Pending tail", pendingLocalFinalizationFrom: 0)
        let (model, _) = try workspace(document)
        model.resumeLocalFinalization(id: document.id)
        let observation = model.$busyRecordings.dropFirst().filter(\.isEmpty).sink { _ in
            model.startingRecording = true
        }
        defer { observation.cancel() }

        let mayQuit = await model.cancelLocalWorkForQuit(writer: DocumentTextWriter())

        XCTAssertFalse(mayQuit)
        XCTAssertEqual(model.quitWork, .recording)
    }

    private func workspace(_ document: RecordingDocument) throws -> (WorkspaceModel, LibraryStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Sift-Quit-\(UUID())")
        let store = try LibraryStore(rootURL: root)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try store.save(document)
        return (WorkspaceModel(library: store, apiKeyLoader: { nil }), store)
    }
}
