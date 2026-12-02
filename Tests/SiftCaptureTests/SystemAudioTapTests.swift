import AVFoundation
import SiftCore
import XCTest
@testable import SiftCapture

final class SystemAudioTapTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func timestamp(_ seconds: Double) -> AudioTimeStamp {
        var time = AudioTimeStamp()
        time.mHostTime = AVAudioTime.hostTime(forSeconds: seconds)
        time.mFlags = .hostTimeValid
        return time
    }

    private func packet(interleaved: Bool, frames: UInt32 = 80) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                 channels: 2, interleaved: interleaved))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        pcm.frameLength = frames
        let planes = try XCTUnwrap(pcm.floatChannelData)
        for index in 0..<Int(frames) {
            planes[0][index * pcm.stride] = 0.25
            planes[interleaved ? 0 : 1][index * pcm.stride + (interleaved ? 1 : 0)] = -0.625
        }
        return pcm
    }

    func testTapCopiesBothChannelsBeforeHALReusesMemoryAndAlignsToHostTime() async throws {
        for interleaved in [true, false] {
            let folder = try directory()
            let pipeline = CaptureAudioIO(directory: folder, source: .system, onLevel: { _ in }, onFailure: { XCTFail($0) })
            let packet = try packet(interleaved: interleaved)
            let receiver = try TapPCMReceiver(format: packet.format, capacity: 512, pipeline: pipeline)
            let origin = try pipeline.arm()
            let release = DispatchSemaphore(value: 0)
            pipeline.queue.async { _ = release.wait(timeout: .now() + 2) }
            receiver.receive(packet.audioBufferList, at: timestamp(origin + 0.02))
            for plane in UnsafeMutableAudioBufferListPointer(packet.mutableAudioBufferList) {
                memset(plane.mData!, 0, Int(plane.mDataByteSize))
            }
            release.signal()
            let result = await pipeline.seal(at: origin + 0.03)
            XCTAssertNil(result.error)
            let asset = try XCTUnwrap(result.assets.first)
            XCTAssertEqual(asset.source, .system)
            let file = try AVAudioFile(forReading: folder.appendingPathComponent(asset.relativePath))
            XCTAssertEqual(file.length, 480)
            guard file.length == 480 else { continue }
            let read = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 480))
            try file.read(into: read)
            let planes = try XCTUnwrap(read.floatChannelData)
            XCTAssertEqual(planes[0][319], 0)
            XCTAssertEqual(planes[0][320], 0.25)
            XCTAssertEqual(planes[1][399], -0.625)
            XCTAssertEqual(planes[1][400], 0)
        }
    }

    func testTapBackpressureReportsFailureOnceAndPreservesAcceptedPacket() async throws {
        let folder = try directory()
        let warning = expectation(description: "one explicit failure")
        let pipeline = CaptureAudioIO(directory: folder, source: .system, onLevel: { _ in }, onFailure: { _ in warning.fulfill() })
        let packet = try packet(interleaved: true)
        let receiver = try TapPCMReceiver(format: packet.format, capacity: 80, slotCount: 1, pipeline: pipeline)
        let origin = try pipeline.arm()
        let release = DispatchSemaphore(value: 0)
        pipeline.queue.async { _ = release.wait(timeout: .now() + 2) }
        for n in 0..<3 { receiver.receive(packet.audioBufferList, at: timestamp(origin + Double(n) * 0.005)) }
        release.signal()
        let result = await pipeline.seal(at: origin + 0.1)
        await fulfillment(of: [warning], timeout: 1)
        XCTAssertNotNil(result.error)
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(try AVAudioFile(forReading: folder.appendingPathComponent(asset.relativePath)).length, 80)
    }

    func testAppleCaptionWindowCanRetainTapPacketAcrossSlotReuse() throws {
        final class HoldingWindow: SpeechWindow {
            var first: AVAudioPCMBuffer?
            func append(_ buffer: AVAudioPCMBuffer) { if first == nil { first = buffer } }
            func endAudio() {}
            func cancel() {}
        }
        let window = HoldingWindow()
        let pipeline = CaptureAudioIO(directory: try directory(), source: .system, onLevel: { _ in }, onFailure: { XCTFail($0) })
        let captions = LocalCaptions(queue: pipeline.queue, makeWindow: { _ in window }, update: { _ in }, warn: { XCTFail($0) })
        pipeline.installCaptions(captions)
        let packet = try packet(interleaved: true)
        let receiver = try TapPCMReceiver(format: packet.format, capacity: 80, slotCount: 1, pipeline: pipeline)
        let origin = try pipeline.arm()
        receiver.receive(packet.audioBufferList, at: timestamp(origin))
        pipeline.queue.sync {}
        packet.floatChannelData![0][0] = -0.9
        receiver.receive(packet.audioBufferList, at: timestamp(origin + 0.005))
        pipeline.queue.sync {
            XCTAssertEqual(window.first?.floatChannelData?[0][0], 0.25)
        }
    }

    func testVariableDeviceCanDeliverItsAdvertisedMaximumFrameCount() async throws {
        let folder = try directory()
        let pipeline = CaptureAudioIO(directory: folder, source: .system, onLevel: { _ in }, onFailure: { XCTFail($0) })
        let packet = try packet(interleaved: true, frames: 8_208)
        let receiver = try TapPCMReceiver(format: packet.format, capacity: 8_192, variableMaximum: 8_208, pipeline: pipeline)
        let origin = try pipeline.arm()
        receiver.receive(packet.audioBufferList, at: timestamp(origin))
        let result = await pipeline.seal(at: origin + 8_208.0 / 16_000)
        XCTAssertNil(result.error)
        let asset = try XCTUnwrap(result.assets.first)
        let file = try AVAudioFile(forReading: folder.appendingPathComponent(asset.relativePath))
        XCTAssertEqual(file.length, 8_208)
    }

    func testFailedReleaseRetainsResourceAndDependenciesUntilNextAttempt() {
        var releases = [String]()
        var listenerFails = true
        var cleanup = TapCleanup()
        cleanup.own("tap") { releases.append("tap"); return noErr }
        cleanup.own("aggregate") { releases.append("aggregate"); return noErr }
        cleanup.own("listener") {
            releases.append("listener")
            return listenerFails ? kAudioHardwareIllegalOperationError : noErr
        }
        cleanup.own("device stop") { releases.append("stop"); return noErr }
        XCTAssertNotNil(cleanup.release())
        XCTAssertEqual(releases, ["stop", "listener"])
        XCTAssertNotNil(cleanup.release())
        listenerFails = false
        XCTAssertNil(cleanup.release())
        XCTAssertNil(cleanup.release())
        XCTAssertEqual(releases, ["stop", "listener", "listener", "listener", "aggregate", "tap"])
    }
}

@available(macOS 14.4, *)
private final class BlockedRegistration: SystemTapHardware, @unchecked Sendable {
    let unblock = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var calls: [String] = []
    var history: [String] { lock.withLock { calls } }

    func create(_ pipeline: CaptureAudioIO, check: () throws -> Void) throws {
        lock.withLock { calls.append("acquired tap; registering") }
        _ = unblock.wait(timeout: .now() + 6)
        lock.withLock { calls.append("registration returned") }
        try check()
        lock.withLock { calls.append("device started") }
    }

    func tearDown() -> String? {
        lock.withLock { calls.append("released") }
        return nil
    }
}

extension SystemAudioTapTests {
    @MainActor
    func testStopCanCancelBlockedHALStartupWithoutWaitingForDeadline() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("Core Audio tap test") }
        let hardware = BlockedRegistration()
        defer { hardware.unblock.signal() }
        let controller = CaptureController(microphoneAccess: {}, makeSystemTap: {
            SystemAudioTap(hardware: hardware, startupTimeout: .seconds(5))
        })
        let folder = try directory()
        let start = Task { try await controller.start(directory: folder, source: .system, language: "ko", liveCaptions: false) }
        let deadline = ContinuousClock.now + .seconds(1)
        while hardware.history.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(hardware.history, ["acquired tap; registering"])
        let stopped = expectation(description: "cancel returned while native registration blocked")
        let stop = Task {
            let assets = try await controller.stop()
            XCTAssertTrue(assets.isEmpty)
            stopped.fulfill()
        }
        await fulfillment(of: [stopped], timeout: 1.5)
        XCTAssertEqual(hardware.history, ["acquired tap; registering"])
        hardware.unblock.signal()
        try await stop.value
        do { try await start.value; XCTFail("Cancelled registration succeeded") }
        catch is CancellationError {}
        XCTAssertFalse(controller.isRecording)
    }

    @MainActor
    func testQuarantinedSystemRequestAllowsIndependentMicrophoneAndItsStop() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("Core Audio tap test") }
        let hardware = BlockedRegistration()
        defer { hardware.unblock.signal() }
        let controller = CaptureController(microphoneAccess: { throw CaptureFailure("synthetic microphone input reached") },
                                           makeSystemTap: { SystemAudioTap(hardware: hardware, startupTimeout: .milliseconds(80)) })
        let folder = try directory()
        do {
            try await controller.start(directory: folder, source: .system, language: "en", liveCaptions: false)
            XCTFail("Blocked HAL call should time out")
        } catch {}
        do {
            try await controller.start(directory: folder, source: .microphone, language: "en", liveCaptions: false)
            XCTFail("Fixture must not access a physical microphone")
        } catch { XCTAssertEqual(error.localizedDescription, "synthetic microphone input reached") }
        let io = CaptureAudioIO(directory: folder, source: .microphone, onLevel: { _ in }, onFailure: { XCTFail($0) })
        let origin = try controller.arm(io)
        io.acceptMicrophone(try packet(interleaved: false), time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
        io.queue.sync {}
        let assets = try await controller.stop()
        let again = try await controller.stop()
        XCTAssertEqual(assets.map(\.source), [.microphone])
        XCTAssertEqual(again.map(\.id), assets.map(\.id))
        XCTAssertEqual(hardware.history, ["acquired tap; registering"])
    }

    @MainActor
    func testBlockedHALStartupReturnsFailureThenReleasesOnlyAfterRegistrationReturns() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("Core Audio tap test") }
        let hardware = BlockedRegistration()
        defer { hardware.unblock.signal() }
        let controller = CaptureController(microphoneAccess: {}, makeSystemTap: {
            SystemAudioTap(hardware: hardware, startupTimeout: .milliseconds(100))
        })
        let folder = try directory()
        let failed = expectation(description: "startup returned before blocked HAL")
        let start = Task {
            do {
                try await controller.start(directory: folder, source: .mixed, language: "ko", liveCaptions: false)
                XCTFail("Blocked setup must fail")
            } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
            failed.fulfill()
        }
        await fulfillment(of: [failed], timeout: 1.5)
        XCTAssertEqual(hardware.history, ["acquired tap; registering"])
        XCTAssertFalse(controller.isRecording)
        XCTAssertNotNil(controller.errorMessage)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        do {
            try await controller.start(directory: folder, source: .system, language: "en", liveCaptions: false)
            XCTFail("A pending HAL registration must not start a second tap")
        } catch {}
        XCTAssertEqual(hardware.history, ["acquired tap; registering"])
        hardware.unblock.signal()
        await start.value
        let deadline = ContinuousClock.now + .seconds(2)
        while !hardware.history.contains("released"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(hardware.history, ["acquired tap; registering", "registration returned", "released"])
        XCTAssertFalse(controller.isRecording)
        // After a late return, the same controller can release the quarantined owner.
        let released = try await controller.stop()
        XCTAssertTrue(released.isEmpty)
    }
}
