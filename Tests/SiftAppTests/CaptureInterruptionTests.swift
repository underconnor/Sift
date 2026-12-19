import AVFoundation
import Combine
import SiftCore
import XCTest
@testable import SiftCapture
@testable import SiftApp

@MainActor
final class CaptureInterruptionTests: XCTestCase {
    func testSyntheticCaptureProtectsSleepOnlyWhileActivelyRecording() async throws {
        let recording = RecordingDocument(title: "Capture activity", status: .recording)
        let (workspace, store) = try workspace(for: recording)
        let previous = WorkspaceModel.hasActiveWork
        defer { WorkspaceModel.hasActiveWork = previous; workspace.releaseRecordingActivity() }
        workspace.recordingID = recording.id
        let pipeline = CaptureAudioIO(directory: try store.directory(for: recording.id), source: .microphone,
                                      onLevel: { _ in }, onFailure: { XCTFail($0) })
        _ = try workspace.capture.arm(pipeline)
        XCTAssertNotNil(workspace.idleSleepActivity)
        workspace.capture.pause()
        XCTAssertNil(workspace.idleSleepActivity)
        XCTAssertEqual(workspace.quitWork, .recording)
        workspace.capture.resume()
        XCTAssertNotNil(workspace.idleSleepActivity)
        await workspace.stopRecording()
        XCTAssertNil(workspace.idleSleepActivity)
    }

    private func library() throws -> LibraryStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try LibraryStore(rootURL: directory)
    }

    func testInputFailureOutlivesSuccessfulCaptionFinalizationUntilAcknowledged() async throws {
        let store = try library()
        let recording = RecordingDocument(title: "Fixture", status: .recording)
        try store.save(recording)
        let faults = PassthroughSubject<String?, Never>()
        var attention = [Bool]()
        let workspace = WorkspaceModel(library: store, captureErrorEvents: faults.eraseToAnyPublisher(),
                                       captureAttention: { attention.append($0) })
        workspace.recordingID = recording.id
        workspace.lastRecordedID = recording.id
        let stopped = expectation(description: "Workspace saved the unexpectedly stopped recording")
        let subscription = workspace.$recordingID.dropFirst().sink { if $0 == nil { stopped.fulfill() } }
        defer { subscription.cancel() }

        // The fixture replaces only the input device's error publisher and Dock sink.
        // arm, the capture failure, autonomous stop and workspace observation run normally.
        let pipeline = CaptureAudioIO(directory: try store.directory(for: recording.id), source: .microphone,
                                      onLevel: { _ in }, onFailure: { message in
            Task { @MainActor in
                faults.send(message)
                faults.send(message)
                _ = try? await workspace.capture.stop()
            }
        })
        _ = try workspace.capture.arm(pipeline)
        let cause = "오디오 입력 연결이 끊어졌습니다."
        pipeline.queue.async { pipeline.fail(cause) }
        await fulfillment(of: [stopped], timeout: 5)
        let pending = try store.load(id: recording.id)
        let offset = try XCTUnwrap(pending.pendingLocalFinalizationFrom)
        XCTAssertTrue(workspace.commitFinalizationTail([], id: recording.id, from: offset,
                                                       baseRevisionID: pending.activeFinalRevisionID))
        workspace.localAI.captionStatus = "로컬 전사 저장됨"

        XCTAssertEqual(workspace.captureInterruption, cause)
        XCTAssertTrue(workspace.localCaptionStatus.contains(cause))
        XCTAssertFalse(workspace.localCaptionStatus.contains("로컬 전사 저장됨"))
        XCTAssertEqual(attention, [true])
        XCTAssertEqual(try store.load(id: recording.id).lastError, cause)
        workspace.dismissCaptureInterruption()
        XCTAssertNil(workspace.captureInterruption)
        XCTAssertEqual(workspace.localCaptionStatus, "로컬 전사 저장됨")
        XCTAssertEqual(attention, [true, false])
        XCTAssertEqual(try store.load(id: recording.id).lastError, cause)
    }

    func testNewActiveRecordingClearsPriorAlertAndIgnoresInactiveErrors() async throws {
        let store = try library()
        let first = RecordingDocument(title: "First", status: .recording)
        let second = RecordingDocument(title: "Second", status: .recording)
        try store.save(first)
        try store.save(second)
        let faults = PassthroughSubject<String?, Never>()
        var attention = [Bool]()
        let workspace = WorkspaceModel(library: store, captureErrorEvents: faults.eraseToAnyPublisher(),
                                       captureAttention: { attention.append($0) })

        workspace.recordingID = first.id
        workspace.lastRecordedID = first.id
        faults.send("입력 시작 실패")
        XCTAssertNil(workspace.captureInterruption)
        let old = CaptureAudioIO(directory: try store.directory(for: first.id), source: .system,
                                 onLevel: { _ in }, onFailure: { _ in })
        let oldStart = try workspace.capture.arm(old)
        try writeFixturePacket(to: old, at: oldStart)
        faults.send("이전 입력 중단")
        await workspace.stopRecording()
        XCTAssertEqual(attention, [true])
        workspace.recordingID = second.id
        workspace.lastRecordedID = second.id
        let current = CaptureAudioIO(directory: try store.directory(for: second.id), source: .system,
                                     onLevel: { _ in }, onFailure: { XCTFail($0) })
        let start = try workspace.capture.arm(current)
        XCTAssertNil(workspace.captureInterruption)
        XCTAssertEqual(attention, [true, false])

        try writeFixturePacket(to: current, at: start)
        await workspace.stopRecording()
        faults.send("늦은 종료 오류")
        XCTAssertNil(workspace.captureInterruption)
        XCTAssertEqual(attention, [true, false])
        XCTAssertNil(try store.load(id: second.id).lastError)
    }

    private func writeFixturePacket(to pipeline: CaptureAudioIO, at start: Double) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let packet = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32))
        packet.frameLength = 32
        packet.floatChannelData![0].initialize(repeating: 0, count: 32)
        pipeline.queue.sync { pipeline.acceptTap(packet, host: start) }
    }
}
