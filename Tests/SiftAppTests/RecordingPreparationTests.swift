import AVFoundation
import Combine
import os
import SiftCore
import XCTest
@testable import SiftCapture
@testable import SiftApp

@MainActor
final class RecordingPreparationTests: XCTestCase {
    func testCancelWaitingPreparationKeepsUserEditsAndAllowsAnotherStart() async throws {
        let entered = expectation(description: "First microphone request")
        var permission: CheckedContinuation<Void, Never>?
        let capture = CaptureController(microphoneAccess: {
            if permission == nil {
                await withCheckedContinuation {
                    permission = $0
                    entered.fulfill()
                }
            }
            throw CaptureFailure("Unavailable fixture input")
        })
        let (model, store) = try workspace(capture)
        model.localAI.installed = true
        let start = Task { await model.startRecording(title: "First") }
        await fulfillment(of: [entered], timeout: 2)
        let id = try XCTUnwrap(model.recordingID)
        XCTAssertEqual(model.recordingActionTitle, "준비 취소")
        XCTAssertEqual(model.localCaptionStatus, "오디오 입력을 준비하고 있습니다.")
        XCTAssertTrue(model.patch(id: id) { $0.notes = "Keep this note" })

        await model.stopRecording()
        await start.value

        XCTAssertNil(model.recordingID)
        XCTAssertEqual(model.quitWork, .idle)
        XCTAssertFalse(model.localCaptionStatus.contains("듣고"))
        let saved = try store.load(id: id)
        XCTAssertEqual(saved.status, .failed)
        XCTAssertTrue(saved.lastError?.contains("준비를 취소") == true)
        XCTAssertEqual(saved.notes, "Keep this note")
        XCTAssertTrue(saved.audioFiles.isEmpty)
        XCTAssertNil(saved.pendingLocalFinalizationFrom)
        XCTAssertFalse(model.isLocalProcessing(id))
        permission?.resume()
        await model.startRecording(title: "Second")
        XCTAssertEqual(model.documents.count, 2)
        let second = try XCTUnwrap(model.documents.first { $0.id != id })
        XCTAssertEqual(second.lastError, "Unavailable fixture input")
        XCTAssertEqual(try store.load(id: id), saved)
    }

    func testCancelAndQuitKeepsAnUnsavedPreparationResultForRetry() async throws {
        let entered = expectation(description: "Preparing")
        let capture = CaptureController(microphoneAccess: {
            entered.fulfill()
            try await Task.sleep(for: .seconds(20))
            throw CaptureFailure("Unexpected readiness")
        })
        let (model, store) = try workspace(capture)
        let start = Task { await model.startRecording(title: "Retry") }
        await fulfillment(of: [entered], timeout: 2)
        let id = try XCTUnwrap(model.recordingID)
        let manifest = try store.directory(for: id).appendingPathComponent("recording.json")
        let saved = try Data(contentsOf: manifest)
        try Data("broken".utf8).write(to: manifest, options: .atomic)

        let mayQuit = await model.cancelPreparationForQuit(id: id, writer: DocumentTextWriter())
        await start.value

        XCTAssertFalse(mayQuit)
        XCTAssertTrue(model.recordingNeedsSave)
        XCTAssertEqual(model.recordingID, id)
        XCTAssertEqual(model.quitWork, .recording)
        try saved.write(to: manifest, options: .atomic)
        await model.stopRecording()
        XCTAssertNil(model.recordingID)
        XCTAssertEqual(try store.load(id: id).status, .failed)
        XCTAssertTrue(try store.load(id: id).lastError?.contains("준비를 취소") == true)
    }

    func testQuitCancelsOnlyTheRequestedPreparationAndFlushesNotes() async throws {
        let entered = expectation(description: "Waiting for input")
        let capture = CaptureController(microphoneAccess: {
            entered.fulfill()
            try await Task.sleep(for: .seconds(20))
            throw CaptureFailure("Unexpected readiness")
        })
        let (model, store) = try workspace(capture)
        let start = Task { await model.startRecording(title: "Quit") }
        await fulfillment(of: [entered], timeout: 2)
        let id = try XCTUnwrap(model.recordingID)
        let writer = DocumentTextWriter()
        writer.update(\.notes, to: "Last edit", id: id, model: model)

        let staleMayQuit = await model.cancelPreparationForQuit(id: UUID(), writer: writer)
        XCTAssertFalse(staleMayQuit)
        XCTAssertEqual(model.recordingID, id)
        let currentMayQuit = await model.cancelPreparationForQuit(id: id, writer: writer)
        await start.value

        XCTAssertTrue(currentMayQuit)
        let saved = try store.load(id: id)
        XCTAssertEqual(saved.notes, "Last edit")
        XCTAssertEqual(saved.status, .failed)
        XCTAssertFalse(WorkspaceModel.hasActiveWork)
    }

    func testCancelPressedAsInputArmsSealsAudioInsteadOfDiscardingIt() async throws {
        let input = OSAllocatedUnfairLock(initialState: Optional<CaptureAudioIO>.none)
        let microphone = MicrophoneInput(open: { pipeline, _ in
            input.withLock { $0 = pipeline }
            return {}
        })
        let capture = CaptureController(microphoneAccess: {}, microphone: microphone)
        let (model, store) = try workspace(capture)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let packet = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128))
        packet.frameLength = 128
        packet.floatChannelData![0].initialize(repeating: 0.1, count: 128)
        var stop: Task<Void, Never>?
        let observation = capture.$isRecording.sink { recording in
            guard recording, let id = model.recordingID, let pipeline = input.withLock({ $0 }) else { return }
            XCTAssertTrue(model.startingRecording)
            pipeline.acceptMicrophone(packet, time: AVAudioTime(hostTime: mach_absolute_time()))
            pipeline.queue.sync {}
            stop = Task {
                let staleMayQuit = await model.cancelPreparationForQuit(id: id, writer: DocumentTextWriter())
                XCTAssertFalse(staleMayQuit)
                await model.stopRecording()
            }
        }
        defer { observation.cancel() }

        await model.startRecording(title: "Armed")
        let stopTask = try XCTUnwrap(stop)
        await stopTask.value

        let id = try XCTUnwrap(model.lastRecordedID)
        await model.localTasks[id]?.value
        let saved = try store.load(id: id)
        XCTAssertNil(model.recordingID)
        XCTAssertEqual(saved.status, .ready)
        XCTAssertNil(saved.lastError)
        let audio = try XCTUnwrap(saved.audioFiles.first)
        let file = try AVAudioFile(forReading: store.audioURL(recordingID: id, asset: audio))
        XCTAssertGreaterThan(file.length, 0)
    }

    func testBlockedMicrophoneFactoryCanBeCancelledBeforeHardwareReturns() async throws {
        let entered = expectation(description: "Hardware startup blocked")
        let released = expectation(description: "Late microphone handle released")
        let unblock = DispatchSemaphore(value: 0)
        defer { unblock.signal() }
        let microphone = MicrophoneInput(open: { _, _ in
            entered.fulfill()
            _ = unblock.wait(timeout: .now() + 5)
            return { released.fulfill() }
        })
        let (model, store) = try workspace(CaptureController(microphoneAccess: {}, microphone: microphone))
        let start = Task { await model.startRecording(title: "Blocked device") }
        await fulfillment(of: [entered], timeout: 2)
        let id = try XCTUnwrap(model.recordingID)
        let cancelled = expectation(description: "Workspace saved the cancelled preparation")
        let stop = Task {
            await model.stopRecording()
            cancelled.fulfill()
        }
        await fulfillment(of: [cancelled], timeout: 1)
        XCTAssertEqual(try store.load(id: id).status, .failed)
        XCTAssertNil(model.recordingID)

        unblock.signal()
        await fulfillment(of: [released], timeout: 2)
        await start.value
        await stop.value
        XCTAssertFalse(model.capture.isRecording)
    }

    private func workspace(_ capture: CaptureController) throws -> (WorkspaceModel, LibraryStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Sift-Prepare-\(UUID())")
        let store = try LibraryStore(rootURL: root)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let model = WorkspaceModel(library: store, capture: capture, captureAttention: { _ in })
        model.preferences.captureSource = .microphone
        return (model, store)
    }
}
