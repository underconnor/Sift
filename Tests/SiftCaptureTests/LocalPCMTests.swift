import AVFoundation
import SiftCore
import XCTest
@testable import SiftCapture

private final class ReceivedChunks: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CapturedAudioChunk] = []
    func append(_ chunk: CapturedAudioChunk) { lock.withLock { stored.append(chunk) } }
    var all: [CapturedAudioChunk] { lock.withLock { stored } }
}

final class LocalPCMTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func buffer(rate: Double, frames: Int, amplitudes: [Float]) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: UInt32(amplitudes.count)))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)))
        buffer.frameLength = UInt32(frames)
        let planes = try XCTUnwrap(buffer.floatChannelData)
        for channel in amplitudes.indices {
            for frame in 0..<frames {
                planes[channel][frame] = amplitudes[channel] * sin(Float(frame) * 2 * .pi * 400 / Float(rate))
            }
        }
        return buffer
    }

    private func sample(_ pcm: AVAudioPCMBuffer, at host: Double) throws -> CMSampleBuffer {
        try sample(pcm, timestamp: CMTime(seconds: host, preferredTimescale: 1_000_000_000))
    }

    private func sample(_ pcm: AVAudioPCMBuffer, timestamp: CMTime) throws -> CMSampleBuffer {
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(pcm.format.sampleRate)),
                                        presentationTimeStamp: timestamp,
                                        decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: nil, formatDescription: pcm.format.formatDescription,
                                        numSamples: Int(pcm.frameLength), sampleTimings: [timing],
                                        sampleSizes: [Int(pcm.format.streamDescription.pointee.mBytesPerFrame)])
        try sample.setDataBuffer(fromAudioBufferList: pcm.audioBufferList)
        return sample
    }

    private func concatenate(_ chunks: [CapturedAudioChunk], source: AudioSource) -> [Float] {
        var result = [Float]()
        for chunk in chunks where chunk.source == source {
            XCTAssertEqual(chunk.start, Double(result.count) / 16_000, accuracy: 0.000001)
            XCTAssertFalse(chunk.samples.isEmpty)
            XCTAssertLessThanOrEqual(chunk.samples.count, 4_096)
            result.append(contentsOf: chunk.samples)
        }
        return result
    }

    func testUntimedScreenCapturePacketCannotReenterAudioAfterResume() async throws {
        let folder = try directory()
        let io = CaptureAudioIO(directory: folder, source: .system, onLevel: { _ in }, onFailure: { _ in })
        let origin = try io.arm()
        let pcm = try buffer(rate: 16_000, frames: 8, amplitudes: [0.5])
        try io.queue.sync { io.acceptSystem(try sample(pcm, at: origin), clock: nil) }
        io.setPaused(true, at: origin + 0.001)
        io.setPaused(false, at: origin + 0.002)
        let untimed = try sample(pcm, timestamp: .invalid)
        io.queue.sync { io.acceptSystem(untimed, clock: nil) }
        let result = await io.seal(at: origin + 0.01)
        XCTAssertNotNil(result.error)
        let asset = try XCTUnwrap(result.assets.first)
        XCTAssertEqual(asset.duration, 8.0 / 16_000, accuracy: 0.000_001)
    }

    func testPauseClipsDelayedPacketsAndJoinsOriginalsAndLivePCMOnTheSameFrame() async throws {
        let store = try LibraryStore(rootURL: directory())
        var recording = RecordingDocument(title: "Synthetic paused session")
        recording.status = .recording
        try store.save(recording)
        let folder = try store.directory(for: recording.id)
        let chunks = ReceivedChunks()
        let io = CaptureAudioIO(directory: folder, source: .mixed, onLevel: { _ in }, onFailure: { XCTFail($0) },
                                onPCMChunk: { chunks.append($0) })
        let origin = try io.arm()
        // The audio queue may receive these packets after the user has already resumed and paused again.
        io.setPaused(true, at: origin + 0.10)
        io.setPaused(false, at: origin + 0.40)
        io.setPaused(true, at: origin + 0.50)
        let mic = try buffer(rate: 16_000, frames: 8_800, amplitudes: [0.25])
        let system = try buffer(rate: 16_000, frames: 8_800, amplitudes: [-0.25])
        for (pcm, amplitude) in [(mic, Float(0.25)), (system, Float(-0.25))] {
            let values = pcm.floatChannelData![0]
            for index in 0..<1_600 { values[index] = amplitude }
            for index in 1_600..<6_400 { values[index] = 0.95 }
            for index in 6_400..<8_000 { values[index] = amplitude * 2 }
            for index in 8_000..<8_800 { values[index] = 0.95 }
        }
        io.acceptMicrophone(mic, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
        let desktop = try sample(system, at: origin)
        io.queue.sync { io.acceptSystem(desktop, clock: nil) }
        let stale = try buffer(rate: 16_000, frames: 800, amplitudes: [0.95])
        io.acceptMicrophone(stale, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin + 0.20)))
        io.queue.sync { io.acceptTap(stale, host: origin + 0.20) }
        let recovery = try store.captureRecoveryCandidates(id: recording.id)
        XCTAssertEqual(Set(recovery.map(\.relativePath)), ["microphone.caf", "system.caf"])
        for candidate in recovery {
            let open = try AVAudioFile(forReading: folder.appendingPathComponent(candidate.relativePath))
            XCTAssertEqual(open.length, 3_200)
        }
        let result = await io.seal(at: origin + 0.90)
        XCTAssertNil(result.error)
        XCTAssertNil(result.pcmError)
        XCTAssertEqual(result.assets.map(\.source), [.microphone, .system])
        for asset in result.assets {
            let amplitude: Float = asset.source == .microphone ? 0.25 : -0.25
            let expected = Array(repeating: amplitude, count: 1_600) + Array(repeating: amplitude * 2, count: 1_600)
            let stream = concatenate(chunks.all, source: asset.source)
            XCTAssertEqual(stream.count, expected.count)
            let file = try AVAudioFile(forReading: folder.appendingPathComponent(asset.relativePath))
            XCTAssertEqual(file.length, 3_200)
            guard file.length == 3_200, stream.count == 3_200 else { continue }
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3_200))
            try file.read(into: pcm)
            let original = Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: 3_200))
            XCTAssertTrue(original == expected)
            XCTAssertTrue(stream == expected)
        }
    }

    @MainActor
    func testFailedStartDoesNotCarryARecordingSpecificHandlerIntoAnotherSession() async throws {
        let controller = CaptureController()
        controller.onPCMChunk = { _ in XCTFail("An unarmed recording delivered PCM.") }
        do {
            try await controller.start(directory: directory(), source: .imported, language: "ko", liveCaptions: false)
            XCTFail("An imported source cannot arm capture.")
        } catch {
            XCTAssertNil(controller.onPCMChunk)
        }
        let retained = try await controller.stop()
        XCTAssertTrue(retained.isEmpty)
    }

    func testKilledProcessLeavesItsOpenCAFDiscoverableAndDecodable() throws {
        let marker = "SIFT_XCTEST_OPEN_CAF_DIRECTORY"
        if let path = ProcessInfo.processInfo.environment[marker] {
            let track = AlignedTrack(directory: URL(fileURLWithPath: path), source: .microphone)
            let packet = try buffer(rate: 16_000, frames: 16_000, amplitudes: [0.5])
            for second in 0..<8 { try track.append(packet, at: Double(second)) }
            withExtendedLifetime(track) { _ = kill(getpid(), SIGKILL) }
            XCTFail("Child writer should terminate before closing its file.")
            return
        }
        let store = try LibraryStore(rootURL: directory())
        var recording = RecordingDocument(title: "Synthetic interrupted capture")
        recording.status = .recording
        try store.save(recording)
        let recordingDirectory = try store.directory(for: recording.id)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xctest", "-XCTest", "SiftCaptureTests.LocalPCMTests/testKilledProcessLeavesItsOpenCAFDiscoverableAndDecodable",
                             Bundle(for: Self.self).bundleURL.path]
        var environment = ProcessInfo.processInfo.environment
        environment[marker] = recordingDirectory.path
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, SIGKILL)
        let candidates = try store.captureRecoveryCandidates(id: recording.id)
        XCTAssertEqual(candidates.map(\.relativePath), ["microphone.caf"])
        let asset = try XCTUnwrap(candidates.first)
        let file = try AVAudioFile(forReading: recordingDirectory.appendingPathComponent(asset.relativePath))
        XCTAssertEqual(file.length, 128_000)
        guard file.length == 128_000 else { return }
        let decoded = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
        try file.read(into: decoded)
        XCTAssertEqual(decoded.frameLength, 128_000)
        XCTAssertEqual(decoded.floatChannelData![0][10], 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded.floatChannelData![0][127_970], 0.5, accuracy: 0.001)
    }

    func testIndependentLiveInputsResampleToMonoAndStopOnTheSharedClock() async throws {
        let chunks = ReceivedChunks()
        let microphoneLive = expectation(description: "microphone before stop")
        let systemLive = expectation(description: "desktop before stop")
        let io = CaptureAudioIO(directory: try directory(), source: .mixed, onLevel: { _ in }, onFailure: { XCTFail($0) },
                                onPCMChunk: { chunk in
            chunks.append(chunk)
            if chunk.start == 0 {
                if chunk.source == .microphone { microphoneLive.fulfill() }
                if chunk.source == .system { systemLive.fulfill() }
            }
        })
        let origin = try io.arm()
        let mic = try buffer(rate: 44_100, frames: 22_050, amplitudes: [0.7])
        let system = try buffer(rate: 48_000, frames: 24_000, amplitudes: [0, 0.6])
        io.acceptMicrophone(mic, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
        let desktop = try sample(system, at: origin + 0.1)
        io.queue.sync { io.acceptSystem(desktop, clock: nil) }
        await fulfillment(of: [microphoneLive, systemLive], timeout: 4)
        let result = await io.seal(at: origin + 0.625)
        XCTAssertNil(result.error)
        XCTAssertNil(result.pcmError)
        XCTAssertEqual(result.assets.count, 2)
        let microphone = concatenate(chunks.all, source: .microphone)
        let desktopSamples = concatenate(chunks.all, source: .system)
        XCTAssertEqual(microphone.count, 10_000)
        XCTAssertEqual(desktopSamples.count, 10_000)
        guard microphone.count == 10_000, desktopSamples.count == 10_000 else { return }
        XCTAssertEqual(microphone[1_610], 0.7, accuracy: 0.02)
        XCTAssertLessThan(abs(desktopSamples[1_200]), 0.001)
        XCTAssertEqual(desktopSamples[3_210], 0.3, accuracy: 0.02)
        XCTAssertLessThan(abs(microphone[8_900]), 0.001)
        XCTAssertLessThan(abs(desktopSamples[9_850]), 0.001)
        let countAtStop = chunks.all.count
        io.acceptMicrophone(mic, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin + 0.8)))
        io.queue.sync { io.acceptSystem(desktop, clock: nil) }
        XCTAssertEqual(chunks.all.count, countAtStop)
    }

    func testShortPreviewFlushesOnlySamplesInsideStartAndStopBoundaries() async throws {
        let chunks = ReceivedChunks()
        let io = CaptureAudioIO(directory: try directory(), source: .microphone,
                                onLevel: { _ in }, onFailure: { XCTFail($0) }, onPCMChunk: { chunks.append($0) })
        let epoch = try io.arm()
        let packet = try buffer(rate: 16_000, frames: 1_600, amplitudes: [0.75])
        io.setCutoff(epoch + 0.03)
        io.acceptMicrophone(packet, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: epoch - 0.02)))
        let result = await io.seal(at: epoch + 0.03)
        XCTAssertNil(result.pcmError)
        let output = concatenate(chunks.all, source: .microphone)
        XCTAssertEqual(output.count, 480)
        guard output.count == 480 else { return }
        let expected = try XCTUnwrap(packet.floatChannelData)[0]
        for index in output.indices { XCTAssertEqual(output[index], expected[320 + index]) }
    }

    func testStalledPreviewDoesNotBlockOriginalAndRecoversEverySample() async throws {
        let chunks = ReceivedChunks()
        let entered = expectation(description: "consumer suspended")
        let behind = expectation(description: "preview lag reported")
        let recovered = expectation(description: "preview caught up")
        let release = DispatchSemaphore(value: 0)
        let io = CaptureAudioIO(directory: try directory(), source: .microphone, onLevel: { _ in }, onFailure: { XCTFail($0) },
                                onPCMChunk: { chunk in
            if chunk.start == 0 {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 5)
            }
            chunks.append(chunk)
        }, onPCMLag: { lagging in
            if lagging { behind.fulfill() } else { recovered.fulfill() }
        })
        let origin = try io.arm()
        let first = try buffer(rate: 16_000, frames: 4_800, amplitudes: [0.5])
        io.acceptMicrophone(first, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
        await fulfillment(of: [entered], timeout: 3)
        let next = try buffer(rate: 16_000, frames: 160, amplitudes: [0.5])
        for n in 0..<60 {
            let t = origin + 0.30 + Double(n) / 100
            io.acceptMicrophone(next, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: t)))
            io.queue.sync {}
        }
        let tail = try buffer(rate: 16_000, frames: 24_000, amplitudes: [0.5])
        io.acceptMicrophone(tail, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin + 0.9)))
        await fulfillment(of: [behind], timeout: 3)
        XCTAssertTrue(chunks.all.isEmpty)
        let liveFile = try AVAudioFile(forReading: io.directory.appendingPathComponent("microphone.caf"))
        XCTAssertEqual(liveFile.length, 38_400)
        release.signal()
        let result = await io.seal(at: origin + 2.4)
        await fulfillment(of: [recovered], timeout: 2)
        XCTAssertNil(result.pcmError)
        XCTAssertNil(result.error)
        let stream = concatenate(chunks.all, source: .microphone)
        XCTAssertEqual(stream.count, 38_400)
        guard stream.count == 38_400 else { return }
        for index in stride(from: 10, to: stream.count, by: 160) {
            XCTAssertEqual(stream[index], 0.5, accuracy: 0.0001)
        }
    }

    func testDiscardStopsBeforeASuspendedCallbackReturnsAndKeepsCompleteOriginals() async throws {
        let chunks = ReceivedChunks()
        let entered = expectation(description: "preview blocked inside first callback")
        let returned = expectation(description: "old callback released")
        let sealed = expectation(description: "both originals closed before callback release")
        let unexpected = expectation(description: "no later callback from the discarded recording")
        unexpected.isInverted = true
        let release = DispatchSemaphore(value: 0)
        let io = CaptureAudioIO(directory: try directory(), source: .mixed, onLevel: { _ in }, onFailure: { XCTFail($0) },
                                onPCMChunk: { chunk in
            chunks.append(chunk)
            let count = chunks.all.count
            guard count == 1 else {
                if count == 2 { unexpected.fulfill() }
                return
            }
            entered.fulfill()
            _ = release.wait(timeout: .now() + 6)
            returned.fulfill()
        })
        let origin = try io.arm()
        let mic = try buffer(rate: 16_000, frames: 24_000, amplitudes: [0.75])
        let desktop = try buffer(rate: 48_000, frames: 72_000, amplitudes: [0, 0.5])
        io.acceptMicrophone(mic, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
        let sample = try sample(desktop, at: origin)
        io.queue.sync { io.acceptSystem(sample, clock: nil) }
        await fulfillment(of: [entered], timeout: 3)
        let result = Task {
            let result = await io.seal(at: origin + 1.5, discardPendingPCM: true)
            sealed.fulfill()
            return result
        }
        await fulfillment(of: [sealed], timeout: 1.5)
        release.signal()
        await fulfillment(of: [returned], timeout: 3)
        let finished = await result.value
        XCTAssertNil(finished.error)
        XCTAssertNil(finished.pcmError)
        XCTAssertEqual(finished.assets.count, 2)
        for asset in finished.assets {
            let file = try AVAudioFile(forReading: io.directory.appendingPathComponent(asset.relativePath))
            let isMic = asset.source == .microphone
            let frames = isMic ? Int64(24_000) : Int64(72_000)
            XCTAssertEqual(file.length, frames)
            guard file.length == frames else { continue }
            let index = isMic ? 10 : 30
            file.framePosition = frames - (isMic ? 40 : 120)
            let tail = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 40))
            try file.read(into: tail)
            XCTAssertEqual(tail.floatChannelData![isMic ? 0 : 1][index], isMic ? 0.75 : 0.5, accuracy: 0.001)
        }
        await fulfillment(of: [unexpected], timeout: 0.1)
        XCTAssertEqual(chunks.all.count, 1)
    }

    func testDiscardCanUpgradeAnAlreadyRegisteredDrain() async throws {
        let entered = expectation(description: "consumer entered")
        let done = expectation(description: "waiting drain resumed exactly once")
        let returned = expectation(description: "consumer unwound")
        let release = DispatchSemaphore(value: 0)
        let feed = LocalPCMFeed(handler: { _ in
            entered.fulfill()
            _ = release.wait(timeout: .now() + 5)
            returned.fulfill()
        }, warn: { XCTFail($0) }, lagChanged: { _ in })
        let track = AlignedTrack(directory: try directory(), source: .microphone)
        try track.append(buffer(rate: 16_000, frames: 16_000, amplitudes: [0.5]), at: 0)
        feed.offer(try XCTUnwrap(track.pcmProgress))
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertNotNil(track.close())
        feed.finish { error in XCTAssertNil(error); done.fulfill() }
        feed.stopDelivery()
        feed.stopDelivery()
        await fulfillment(of: [done], timeout: 1)
        release.signal()
        await fulfillment(of: [returned], timeout: 3)
    }

    func testTemporaryCAFOpenFailureResumesAtTheSameFrameWhileDesktopContinues() async throws {
        let folder = try directory()
        let mic = AlignedTrack(directory: folder, source: .microphone)
        let desktop = AlignedTrack(directory: folder, source: .system)
        let packet = try buffer(rate: 16_000, frames: 12_000, amplitudes: [0.5])
        try mic.append(packet, at: 0)
        try desktop.append(packet, at: 0)
        let microphone = try XCTUnwrap(mic.pcmProgress)
        let system = try XCTUnwrap(desktop.pcmProgress)
        XCTAssertNotNil(mic.close())
        XCTAssertNotNil(desktop.close())
        let hidden = folder.appendingPathComponent("held.caf")
        let chunks = ReceivedChunks()
        let finished = expectation(description: "both tracks drain")
        let feed = LocalPCMFeed(handler: { chunk in
            chunks.append(chunk)
            // The next microphone reopen fails. The next desktop batch reinstates the file.
            do {
                if chunk.source == .microphone && chunk.start == 0 {
                    try FileManager.default.moveItem(at: microphone.url, to: hidden)
                }
                if chunk.source == .system && chunk.start == 0.25 {
                    try FileManager.default.moveItem(at: hidden, to: microphone.url)
                }
            } catch { XCTFail(error.localizedDescription) }
        }, warn: { XCTFail($0) }, lagChanged: { _ in })
        feed.offer(microphone)
        feed.offer(system)
        feed.finish { error in XCTAssertNil(error); finished.fulfill() }
        await fulfillment(of: [finished], timeout: 3)
        let expected = Array(UnsafeBufferPointer(start: packet.floatChannelData![0], count: 12_000))
        for source in [AudioSource.microphone, .system] {
            let output = concatenate(chunks.all, source: source)
            XCTAssertEqual(output.count, expected.count)
            if output.count == expected.count { XCTAssertEqual(output, expected) }
        }
    }

    func testMissingCAFAtCloseExhaustsDelayedRetriesAndCompletesWithWarning() async throws {
        let missing = try directory().appendingPathComponent("missing.caf")
        let finished = expectation(description: "permanently unavailable track completes drain")
        let warned = expectation(description: "one recording warning")
        let feed = LocalPCMFeed(handler: { _ in XCTFail("Missing file delivered audio") },
                                warn: { _ in warned.fulfill() }, lagChanged: { _ in })
        let start = ContinuousClock.now
        feed.offer(PCMTrackProgress(source: .microphone, url: missing, frames: 4_000, rate: 16_000, channels: 1))
        feed.finish { error in XCTAssertNotNil(error); finished.fulfill() }
        await fulfillment(of: [warned, finished], timeout: 3)
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(290))
    }

    func testIncompatiblePCMFormatWarnsImmediatelyAndHealthyTrackStillDrains() async throws {
        let folder = try directory()
        let track = AlignedTrack(directory: folder, source: .system)
        try track.append(buffer(rate: 16_000, frames: 4_000, amplitudes: [0.5]), at: 0)
        let system = try XCTUnwrap(track.pcmProgress)
        XCTAssertNotNil(track.close())
        let incompatible = PCMTrackProgress(source: .microphone, url: system.url, frames: 4_000, rate: 16_000, channels: 2)
        let chunks = ReceivedChunks()
        let warning = expectation(description: "format failure precedes the next source")
        let finished = expectation(description: "remaining source drains")
        let feed = LocalPCMFeed(handler: { chunks.append($0) }, warn: { _ in
            XCTAssertTrue(chunks.all.isEmpty)
            warning.fulfill()
        }, lagChanged: { _ in })
        feed.offer(incompatible)
        feed.offer(system)
        feed.finish { error in XCTAssertNotNil(error); finished.fulfill() }
        await fulfillment(of: [warning, finished], timeout: 2)
        XCTAssertEqual(chunks.all.map(\.source), [.system])
        XCTAssertEqual(chunks.all.first?.samples.count, 4_000)
    }

    @MainActor
    func testControllerFastStopReturnsTwoOriginalsAndDefaultStopReturnsMixedAssetFirst() async throws {
        for fast in [true, false] {
            let folder = try directory()
            let controller = CaptureController()
            let io = CaptureAudioIO(directory: folder, source: .mixed, onLevel: { _ in }, onFailure: { XCTFail($0) })
            let pcm = try buffer(rate: 16_000, frames: 4_000, amplitudes: [0.5])
            let origin = try controller.arm(io)
            io.acceptMicrophone(pcm, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
            let desktop = try sample(pcm, at: origin)
            io.queue.sync { io.acceptSystem(desktop, clock: nil) }
            let assets = fast ? try await controller.stop(discardPendingPCM: true) : try await controller.stop()
            let expected: [AudioSource] = fast ? [.microphone, .system] : [.mixed, .microphone, .system]
            XCTAssertEqual(assets.map(\.source), expected)
            XCTAssertEqual(controller.retainedAssets.map(\.source), expected)
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            XCTAssertEqual(Set(files), Set(assets.map(\.relativePath)))
            XCTAssertEqual(files.contains { $0.hasSuffix(".m4a") }, !fast)
        }
    }

    @MainActor
    func testFastStopInterruptsAnActiveLegacyMixAndLeavesOnlyOriginals() async throws {
        let folder = try directory()
        let controller = CaptureController()
        let io = CaptureAudioIO(directory: folder, source: .mixed, onLevel: { _ in }, onFailure: { XCTFail($0) })
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000 * 90))
        pcm.frameLength = pcm.frameCapacity
        memset(pcm.floatChannelData![0], 0, Int(pcm.frameLength) * MemoryLayout<Float>.stride)
        let origin = try controller.arm(io)
        io.acceptMicrophone(pcm, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
        let desktop = try sample(pcm, at: origin)
        io.queue.sync { io.acceptSystem(desktop, clock: nil) }
        let legacy = Task { try await controller.stop() }
        let deadline = ContinuousClock.now + .seconds(5)
        // Wait for the actual export destination to open before upgrading the stop.
        while !(try FileManager.default.contentsOfDirectory(atPath: folder.path)).contains(where: { $0.hasPrefix(".") && $0.hasSuffix(".m4a") }) {
            guard ContinuousClock.now < deadline else {
                _ = try await legacy.value
                return XCTFail("Did not observe the AAC exporter writing its temporary file")
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        let fast = try await controller.stop(discardPendingPCM: true)
        XCTAssertEqual(fast.map(\.source), [.microphone, .system])
        let prior = try await legacy.value
        XCTAssertEqual(prior.map(\.id), fast.map(\.id))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), Set(fast.map(\.relativePath)))
        for asset in fast {
            XCTAssertEqual(try AVAudioFile(forReading: folder.appendingPathComponent(asset.relativePath)).length, 1_440_000)
        }
    }

    @MainActor
    func testFastStopUpgradesLegacyDrainBeforeItCanStartMixing() async throws {
        let folder = try directory()
        let controller = CaptureController()
        let entered = expectation(description: "preview stalled")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let io = CaptureAudioIO(directory: folder, source: .mixed, onLevel: { _ in }, onFailure: { XCTFail($0) },
                                onPCMChunk: { _ in
            entered.fulfill()
            _ = release.wait(timeout: .now() + 4)
        })
        let pcm = try buffer(rate: 16_000, frames: 8_000, amplitudes: [0.5])
        let origin = try controller.arm(io)
        io.acceptMicrophone(pcm, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
        let desktop = try sample(pcm, at: origin)
        io.queue.sync { io.acceptSystem(desktop, clock: nil) }
        await fulfillment(of: [entered], timeout: 2)
        let legacy = Task { try await controller.stop() }
        while controller.isRecording { await Task.yield() }
        let fast = try await controller.stop(discardPendingPCM: true)
        XCTAssertEqual(fast.map(\.source), [.microphone, .system])
        let prior = try await legacy.value
        XCTAssertEqual(prior.map(\.id), fast.map(\.id))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), Set(fast.map(\.relativePath)))
    }
}
