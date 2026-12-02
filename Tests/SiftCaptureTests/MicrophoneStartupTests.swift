import Foundation
import XCTest
@testable import SiftCapture

private final class BlockedMicrophone: @unchecked Sendable {
    let entered = XCTestExpectation(description: "Microphone factory entered")
    let released = XCTestExpectation(description: "Late microphone released")
    let unblock = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var events: [String] = []
    var history: [String] { lock.withLock { events } }

    func open(_ pipeline: CaptureAudioIO, check: () throws -> Void) throws -> () -> Void {
        XCTAssertFalse(Thread.isMainThread)
        lock.withLock { events.append("entered") }
        entered.fulfill()
        _ = unblock.wait(timeout: .now() + 5)
        lock.withLock { events.append("returned") }
        // A native call can successfully acquire hardware after its caller has left.
        return { [self] in
            XCTAssertFalse(Thread.isMainThread)
            lock.withLock { events.append("released") }
            released.fulfill()
        }
    }
}

final class MicrophoneStartupTests: XCTestCase {
    @MainActor
    func testPermissionTimeoutAndRetryShareThePendingOSDecision() async throws {
        var reply: CheckedContinuation<Void, Never>?
        var requests = 0
        let microphone = MicrophoneInput(open: { _, _ in
            XCTFail("A pending or expired permission wait must not acquire a microphone")
            return {}
        })
        let controller = CaptureController(microphoneAccess: {
            requests += 1
            await withCheckedContinuation { reply = $0 }
        }, microphonePermissionTimeout: .milliseconds(50), microphone: microphone)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { reply?.resume() }
        for _ in 0..<2 {
            do {
                try await controller.start(directory: directory, source: .microphone, language: "en", liveCaptions: false)
                XCTFail("An unanswered permission prompt must time out")
            } catch { XCTAssertTrue(error.localizedDescription.contains("마이크 권한 확인 시간이 초과")) }
        }
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(controller.isRecording)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    @MainActor
    func testStopCancelsBlockedMicrophoneAndRollsBackItsLateSuccess() async throws {
        try await verifyBlockedMicrophone(cancel: true)
    }

    @MainActor
    func testDeadlineQuarantinesBlockedMicrophoneUntilItsLateSuccessIsReleased() async throws {
        try await verifyBlockedMicrophone(cancel: false)
    }

    @MainActor
    private func verifyBlockedMicrophone(cancel: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hardware = BlockedMicrophone()
        defer { hardware.unblock.signal() }
        let microphone = MicrophoneInput(startupTimeout: cancel ? .seconds(10) : .milliseconds(150),
                                         open: hardware.open)
        let controller = CaptureController(microphoneAccess: {}, microphone: microphone)
        let start = Task {
            try await controller.start(directory: directory, source: .microphone, language: "ko", liveCaptions: false)
        }
        await fulfillment(of: [hardware.entered], timeout: 2)
        let finished = expectation(description: "Startup ended while hardware was still blocked")
        let result = Task {
            if cancel {
                let assets = try await controller.stop()
                XCTAssertTrue(assets.isEmpty)
            }
            do {
                try await start.value
                XCTFail("A cancelled or timed-out start must not arm the recording")
            } catch {
                if cancel { XCTAssertTrue(error is CancellationError) }
                else { XCTAssertTrue(error.localizedDescription.contains("시간이 초과")) }
            }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 1.5)
        XCTAssertFalse(controller.isRecording)
        XCTAssertTrue(controller.retainedAssets.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        do {
            try await controller.start(directory: directory, source: .microphone, language: "en", liveCaptions: false)
            XCTFail("An overlapping request opened another microphone")
        } catch { XCTAssertTrue(error.localizedDescription.contains("이전 마이크 요청")) }
        XCTAssertEqual(hardware.history, ["entered"])
        hardware.unblock.signal()
        await fulfillment(of: [hardware.released], timeout: 2)
        try await result.value
        XCTAssertEqual(hardware.history, ["entered", "returned", "released"])
        XCTAssertFalse(controller.isRecording)
    }
}
