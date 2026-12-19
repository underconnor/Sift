import AVFoundation
import SiftCore
import XCTest
@testable import SiftCapture

final class CaptureTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func tone(amplitude: Float, rate: Double = 16_000, frames: UInt32 = 1_600) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            buffer.floatChannelData![0][index] = amplitude * sin(Float(index) * 2 * .pi * 440 / Float(rate))
        }
        return buffer
    }

    func testClockAlignedTrackInsertsInitialAndInteriorSilenceAndClosesOriginal() throws {
        let directory = try temporaryDirectory()
        let track = AlignedTrack(directory: directory, source: .microphone)
        let tone = try tone(amplitude: 0.75)
        try track.append(tone, at: 0.1)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("microphone.caf").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try track.append(tone, at: 0.3)
        let asset = try XCTUnwrap(track.close())
        XCTAssertEqual(asset.duration, 0.4, accuracy: 0.0001)
        let file = try AVAudioFile(forReading: directory.appendingPathComponent(asset.relativePath))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 6_400))
        try file.read(into: samples)
        XCTAssertEqual(samples.frameLength, 6_400)
        let values = try XCTUnwrap(samples.floatChannelData)[0]
        XCTAssertEqual(values[880], 0)
        XCTAssertGreaterThan(abs(values[1_610]), 0.7)
        XCTAssertEqual(values[4_008], 0)
        XCTAssertGreaterThan(abs(values[4_810]), 0.7)
    }

    func testOverlappingPacketsDoNotDuplicateAudio() throws {
        let track = AlignedTrack(directory: try temporaryDirectory(), source: .system)
        let tone = try tone(amplitude: 0.75)
        try track.append(tone, at: 0)
        try track.append(tone, at: 0.05)
        try track.append(tone, at: 0)
        XCTAssertEqual(try XCTUnwrap(track.close()).duration, 0.15, accuracy: 0.0001)
    }

    func testSystemSampleCopiesInterleavedStereoWithoutLosingRightChannel() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                                channels: 2, interleaved: true))
        let original = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        original.frameLength = 4
        let stereo: [Int16] = [10, -11, 20, -21, 30, -31, 40, -41]
        let samples = try XCTUnwrap(original.int16ChannelData)[0]
        for (index, value) in stereo.enumerated() { samples[index] = value }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: nil, formatDescription: format.formatDescription, numSamples: 4,
                                        sampleTimings: [timing], sampleSizes: [4])
        try sample.setDataBuffer(fromAudioBufferList: original.audioBufferList)
        let packet = try CaptureAudioIO.pcm(from: sample)
        let copied = try packet.copied(from: 1)
        let values = try XCTUnwrap(copied.int16ChannelData)[0]
        XCTAssertEqual(Array(UnsafeBufferPointer(start: values, count: 6)), [20, -21, 30, -31, 40, -41])
        let directory = try temporaryDirectory()
        let track = AlignedTrack(directory: directory, source: .system)
        try track.append(packet, at: 0)
        let asset = try XCTUnwrap(track.close())
        let file = try AVAudioFile(forReading: directory.appendingPathComponent(asset.relativePath))
        let read = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4))
        try file.read(into: read)
        XCTAssertEqual(read.floatChannelData![1][2], Float(-31) / 32_768, accuracy: 0.000001)
    }

    func testInt32OriginalRetainsBitsThatFloat32CannotRepresent() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 48_000, channels: 1, interleaved: true))
        let packet = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        packet.frameLength = 2
        packet.int32ChannelData![0][0] = 123_456_789
        packet.int32ChannelData![0][1] = -123_456_789
        let directory = try temporaryDirectory()
        let track = AlignedTrack(directory: directory, source: .microphone)
        try track.append(packet, at: 0)
        let asset = try XCTUnwrap(track.close())
        let file = try AVAudioFile(forReading: directory.appendingPathComponent(asset.relativePath),
                                   commonFormat: .pcmFormatInt32, interleaved: true)
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2))
        try file.read(into: output)
        XCTAssertEqual(output.int32ChannelData![0][0], 123_456_789)
        XCTAssertEqual(output.int32ChannelData![0][1], -123_456_789)
    }

    func testFourChannelMicrophoneRetainsChannelOrderAndLayoutAcrossPadding() throws {
        let directory = try temporaryDirectory()
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false,
                                   channelLayout: layout)
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32))
        input.frameLength = 32
        for channel in 0..<4 {
            for frame in 0..<32 {
                input.floatChannelData![channel][frame] = Float(channel + 1) / 8
            }
        }
        let track = AlignedTrack(directory: directory, source: .microphone)
        try track.append(input, at: 0.01)
        try track.pad(to: 0.02)
        let asset = try XCTUnwrap(track.close())
        let file = try AVAudioFile(forReading: directory.appendingPathComponent(asset.relativePath))
        XCTAssertEqual(file.fileFormat.channelCount, 4)
        XCTAssertEqual(file.fileFormat.channelLayout?.layoutTag, layout.layoutTag)
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 960))
        try file.read(into: output)
        XCTAssertEqual(output.frameLength, 960)
        for channel in 0..<4 {
            XCTAssertEqual(output.floatChannelData![channel][479], 0)
            XCTAssertEqual(output.floatChannelData![channel][480], Float(channel + 1) / 8)
            XCTAssertEqual(output.floatChannelData![channel][511], Float(channel + 1) / 8)
            XCTAssertEqual(output.floatChannelData![channel][512], 0)
        }
    }

    func testUnsupportedPackedPCMIsRejectedBeforeCreatingAnOriginal() throws {
        let directory = try temporaryDirectory()
        var description = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsPacked | kAudioFormatFlagIsSignedInteger, mBytesPerPacket: 3,
            mFramesPerPacket: 1, mBytesPerFrame: 3, mChannelsPerFrame: 1, mBitsPerChannel: 24, mReserved: 0)
        let format = try XCTUnwrap(AVAudioFormat(streamDescription: &description))
        let packet = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32))
        packet.frameLength = 32
        let track = AlignedTrack(directory: directory, source: .microphone)
        XCTAssertThrowsError(try track.append(packet, at: 0))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testStopCutoffIncludesOnlyAudioInsideRecordingInterval() async throws {
        let directory = try temporaryDirectory()
        let pipeline = CaptureAudioIO(directory: directory, source: .microphone, onLevel: { _ in }, onFailure: { XCTFail($0) })
        let epoch = try pipeline.arm()
        let packet = try tone(amplitude: 0.7)
        pipeline.setCutoff(epoch + 0.05)
        pipeline.acceptMicrophone(packet, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: epoch - 0.02)))
        let result = await pipeline.seal(at: epoch + 0.05)
        XCTAssertNil(result.error)
        let file = try AVAudioFile(forReading: directory.appendingPathComponent(XCTUnwrap(result.assets.first).relativePath))
        XCTAssertEqual(file.length, 800)
        let read = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 800))
        try file.read(into: read)
        XCTAssertEqual(read.floatChannelData![0][5], packet.floatChannelData![0][325], accuracy: 0.00001)
    }

    func testWriteFailureRetainsActualAudioWithoutPaddingPastFailure() async throws {
        let directory = try temporaryDirectory()
        let pipeline = CaptureAudioIO(directory: directory, source: .microphone, onLevel: { _ in }, onFailure: { _ in })
        let epoch = try pipeline.arm()
        pipeline.acceptMicrophone(try tone(amplitude: 0.5),
                                  time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: epoch)))
        pipeline.queue.sync { pipeline.fail("test interruption") }
        let result = await pipeline.seal(at: epoch + 1)
        XCTAssertEqual(result.error, "test interruption")
        XCTAssertEqual(try XCTUnwrap(result.assets.first).duration, 0.1, accuracy: 0.0001)
    }

    func testFailureBeforeArmingPreventsRecordingStart() throws {
        let io = CaptureAudioIO(directory: try temporaryDirectory(), source: .system, onLevel: { _ in }, onFailure: { _ in })
        io.queue.sync { io.fail("stream failed before arming") }
        XCTAssertThrowsError(try io.arm()) { error in
            XCTAssertEqual(error.localizedDescription, "stream failed before arming")
        }
    }

    @MainActor
    func testControllerStopsWhilePausedWithFrozenElapsedAndStartsANewSession() async throws {
        let folder = try temporaryDirectory()
        let controller = CaptureController()
        let io = CaptureAudioIO(directory: folder, source: .microphone, onLevel: { _ in }, onFailure: { XCTFail($0) })
        let origin = try controller.arm(io)
        let ticking = try XCTUnwrap(controller.timer)
        XCTAssertTrue(ticking.isValid)
        io.acceptMicrophone(try tone(amplitude: 0.3, frames: 1),
                            time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: origin)))
        try await Task.sleep(for: .milliseconds(15))
        controller.pause()
        controller.pause()
        XCTAssertFalse(ticking.isValid)
        XCTAssertNil(controller.timer)
        let frozen = controller.elapsed
        XCTAssertTrue(controller.isRecording)
        XCTAssertTrue(controller.isPaused)
        XCTAssertEqual(controller.level, 0)
        try await Task.sleep(for: .milliseconds(25))
        let assets = try await controller.stop()
        XCTAssertFalse(controller.isRecording)
        XCTAssertFalse(controller.isPaused)
        XCTAssertEqual(controller.elapsed, frozen, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(assets.first).duration, frozen, accuracy: 1.0 / 16_000)
        let second = CaptureAudioIO(directory: folder, source: .microphone, onLevel: { _ in }, onFailure: { XCTFail($0) })
        _ = try controller.arm(second)
        controller.pause()
        controller.resume()
        controller.resume()
        let resumed = try XCTUnwrap(controller.timer)
        XCTAssertTrue(resumed.isValid)
        XCTAssertFalse(controller.isPaused)
        second.acceptMicrophone(try tone(amplitude: 0.5, frames: 1),
                                time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: CaptureAudioIO.hostTime)))
        second.queue.sync {}
        let next = try await controller.stop()
        XCTAssertFalse(resumed.isValid)
        XCTAssertNotEqual(try XCTUnwrap(next.first).relativePath, assets.first?.relativePath)
    }

    func testTwoTracksOfDifferentSampleRatesMixWithBothOffsetsAndRetainOriginals() async throws {
        let directory = try temporaryDirectory()
        let mic = AlignedTrack(directory: directory, source: .microphone)
        let system = AlignedTrack(directory: directory, source: .system)
        try mic.append(tone(amplitude: 0.65), at: 0.1)
        try system.append(tone(amplitude: 0.65, rate: 48_000, frames: 4_800), at: 0.3)
        let originals = try [XCTUnwrap(mic.close()), XCTUnwrap(system.close())]
        let inputs = originals.map { directory.appendingPathComponent($0.relativePath) }
        let before = try inputs.map { try Data(contentsOf: $0) }
        let output = directory.appendingPathComponent("mixed.m4a")
        try await CaptureAudioExporter.export(tracks: inputs, to: output)
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try inputs.map { try Data(contentsOf: $0) }, before)
        let file = try AVAudioFile(forReading: output)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
        try file.read(into: buffer)
        let rate = file.processingFormat.sampleRate
        XCTAssertEqual(Double(buffer.frameLength) / rate, 0.4, accuracy: 0.035)
        let values = try XCTUnwrap(buffer.floatChannelData)[0]
        func peak(_ start: Double, _ end: Double) -> Float {
            (Int(start * rate)..<Int(end * rate)).map { abs(values[$0]) }.max() ?? 0
        }
        XCTAssertLessThan(peak(0.02, 0.07), 0.02)
        XCTAssertGreaterThan(peak(0.12, 0.17), 0.13)
        XCTAssertLessThan(peak(0.23, 0.27), 0.02)
        XCTAssertGreaterThan(peak(0.32, 0.37), 0.13)
    }

    func testCaptionRotationsReplacePartialAndRejectLateCallbackWithoutLosingText() throws {
        var timeline = CaptionTimeline()
        let first = timeline.begin(at: 1.5)
        timeline.update(id: first, text: "안", start: 0.2, end: 0.4, final: false)
        let stableID = try XCTUnwrap(timeline.segments.first?.id)
        timeline.update(id: first, text: "안녕하세요", start: 0.2, end: 0.8, final: false)
        let second = timeline.begin(at: 51.5)
        timeline.update(id: first, text: "late", start: 0, end: 39, final: true)
        timeline.update(id: second, text: "hello", start: 0.3, end: 0.9, final: true)
        XCTAssertEqual(timeline.segments.map(\.text), ["안녕하세요", "hello"])
        XCTAssertEqual(timeline.segments.first?.id, stableID)
        XCTAssertEqual(timeline.segments.map(\.isFinal), [false, true])
        XCTAssertEqual(timeline.segments[0].end, 2.3, accuracy: 0.001)
        XCTAssertEqual(timeline.segments[1].start, 51.8, accuracy: 0.001)
    }

    func testSpeechRotationDrainsPreviousWindowAndReplaysQueuedAudioBeforeStopFinalizes() throws {
        let queue = DispatchQueue(label: "test.caption")
        let audio = try tone(amplitude: 0.1)
        var windows = [SpeechWindowDouble]()
        var segments = [TranscriptSegment]()
        var completed = false
        let captions = LocalCaptions(queue: queue, makeWindow: { callback in
            let window = SpeechWindowDouble(callback: callback)
            windows.append(window)
            return window
        }, update: { segments = $0 }, warn: { _ in })
        queue.sync {
            captions.append(audio, at: 0)
            windows[0].emit("first", final: false)
        }
        queue.sync {
            captions.append(audio, at: 50.2)
            XCTAssertEqual(windows.count, 1)
            XCTAssertTrue(windows[0].ended)
            windows[0].emit("first final", final: true)
        }
        queue.sync {
            XCTAssertEqual(windows.count, 2)
            XCTAssertEqual(windows[1].frames, 1_600)
            windows[0].emit("stale", final: true)
            captions.finish { completed = true }
            XCTAssertFalse(completed)
            windows[1].emit("second final", final: true)
        }
        queue.sync {
            XCTAssertTrue(completed)
            XCTAssertEqual(segments.map(\.text), ["first final", "second final"])
            XCTAssertEqual(segments[1].start, 50.2, accuracy: 0.001)
        }
    }

    func testPauseFinishesAppleSpeechWindowAndResumesAtActiveTime() async throws {
        let io = CaptureAudioIO(directory: try temporaryDirectory(), source: .system, onLevel: { _ in }, onFailure: { XCTFail($0) })
        let audio = try tone(amplitude: 0.2)
        var windows: [SpeechWindowDouble] = []
        io.installCaptions(LocalCaptions(queue: io.queue, makeWindow: { callback in
            let window = SpeechWindowDouble(callback: callback)
            windows.append(window)
            return window
        }, update: { _ in }, warn: { XCTFail($0) }))
        let origin = try io.arm()
        io.queue.sync { io.acceptTap(audio, host: origin) }
        io.setPaused(true, at: origin + 0.10)
        io.queue.sync {
            XCTAssertTrue(windows.first?.ended == true)
            io.acceptTap(audio, host: origin + 0.2)
            windows.first?.emit("before", final: true)
        }
        io.setPaused(false, at: origin + 0.60)
        io.queue.sync {
            io.acceptTap(audio, host: origin + 0.3)
            io.acceptTap(audio, host: origin + 0.60)
            XCTAssertEqual(windows.map(\.frames), [1_600, 1_600])
            windows.first?.emit("late callback", final: true)
            windows.last?.emit("after", final: true)
        }
        let result = await io.seal(at: origin + 0.70)
        XCTAssertEqual(result.segments.map(\.text), ["before", "after"])
        XCTAssertEqual(try XCTUnwrap(result.segments.last).start, 0.10, accuracy: 0.000_01)
    }

    func testDelayedBeforePauseAudioClosesAfterSpeechQueueDrainsWithoutLightingMeter() async throws {
        var levels = [Float]()
        let io = CaptureAudioIO(directory: try temporaryDirectory(), source: .system,
                                onLevel: { levels.append($0) }, onFailure: { XCTFail($0) })
        var windows = [SpeechWindowDouble]()
        io.installCaptions(LocalCaptions(queue: io.queue, makeWindow: { callback in
            let window = SpeechWindowDouble(callback: callback)
            windows.append(window)
            return window
        }, update: { _ in }, warn: { XCTFail($0) }))
        let origin = try io.arm()
        let audio = try tone(amplitude: 0.5)
        io.queue.sync { io.acceptTap(audio, host: origin) }
        io.setPaused(true, at: origin + 0.3)
        io.queue.sync {
            io.acceptTap(audio, host: origin + 0.1)
            io.acceptTap(audio, host: origin + 0.2)
            windows.first?.emit("before", final: true)
        }
        io.queue.sync {
            XCTAssertEqual(windows.map(\.frames), [1600, 3200])
            XCTAssertTrue(windows.last?.ended == true)
            XCTAssertTrue(levels.isEmpty)
            windows.last?.emit("trailing", final: true)
        }
        let result = await io.seal(at: origin + 0.6)
        XCTAssertEqual(result.segments.map(\.text), ["before", "trailing"])
    }

    func testResumedInputKeepsItsSubmillisecondOffsetAndToleratesLaterDeviceJitter() async throws {
        let io = CaptureAudioIO(directory: try temporaryDirectory(), source: .system, onLevel: { _ in }, onFailure: { XCTFail($0) })
        let audio = try tone(amplitude: 0.5)
        for frame in 0..<1_600 { audio.floatChannelData![0][frame] = 0.5 }
        let origin = try io.arm()
        io.queue.sync { io.acceptTap(audio, host: origin) }
        io.setPaused(true, at: origin + 0.10)
        io.setPaused(false, at: origin + 0.40)
        // The input resumes four frames later than the shared clock.
        io.queue.sync { io.acceptTap(audio, host: origin + 0.40025) }
        // Four frames of ordinary timestamp jitter inside the period must not discard samples.
        io.queue.sync { io.acceptTap(audio, host: origin + 0.50) }
        let result = await io.seal(at: origin + 0.60025)
        let asset = try XCTUnwrap(result.assets.first)
        let file = try AVAudioFile(forReading: io.directory.appendingPathComponent(asset.relativePath))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_804))
        try file.read(into: pcm)
        XCTAssertEqual(file.length, 4_804)
        guard pcm.frameLength == 4_804 else { return }
        XCTAssertEqual(pcm.floatChannelData![0][1_600], 0)
        XCTAssertEqual(pcm.floatChannelData![0][1_603], 0)
        XCTAssertEqual(pcm.floatChannelData![0][1_604], 0.5)
        XCTAssertEqual(pcm.floatChannelData![0][4_803], 0.5)
    }

    func testMissingSpeechFinalHasBoundedStopAndKeepsLastPartialMarkedProvisional() async throws {
        let queue = DispatchQueue(label: "test.speech.timeout")
        let audio = try tone(amplitude: 0.1)
        var window: SpeechWindowDouble?
        let captions = LocalCaptions(queue: queue, makeWindow: {
            window = SpeechWindowDouble(callback: $0)
            return window!
        }, update: { _ in }, warn: { _ in })
        let finished = expectation(description: "Bounded stop")
        queue.sync {
            captions.append(audio, at: 2)
            window?.emit("provisional", final: false)
            captions.finish { finished.fulfill() }
        }
        await fulfillment(of: [finished], timeout: 4)
        queue.sync {
            XCTAssertEqual(captions.segments.map(\.text), ["provisional"])
            XCTAssertEqual(captions.segments.first?.isFinal, false)
        }
    }

    func testThreeQuietSpeechWindowsStillAllowTheNextUtteranceWithoutWarnings() throws {
        let queue = DispatchQueue(label: "test.speech.quiet")
        let audio = try tone(amplitude: 0)
        var active: SpeechWindowDouble?
        var warnings = [String]()
        let captions = LocalCaptions(queue: queue, makeWindow: {
            active = SpeechWindowDouble(callback: $0)
            return active!
        }, update: { _ in }, warn: { warnings.append($0) })
        for index in 0..<3 {
            queue.sync {
                captions.append(audio, at: Double(index))
                active?.callback(CaptionEvent(text: "", start: 0, end: 0, isFinal: false,
                                              error: NSError(domain: "kAFAssistantErrorDomain", code: 1110)))
            }
        }
        queue.sync {
            captions.append(audio, at: 3)
            active?.emit("heard speech", final: true)
        }
        queue.sync {
            XCTAssertEqual(captions.segments.map(\.text), ["heard speech"])
            XCTAssertTrue(warnings.isEmpty)
        }
    }

    @MainActor
    func testStopDuringPermissionRequestCancelsStartupBeforeOpeningAnyDevice() async throws {
        let directory = try temporaryDirectory()
        let prompted = expectation(description: "Permission pending")
        var reply: CheckedContinuation<Void, Never>?
        let controller = CaptureController(microphoneAccess: {
            await withCheckedContinuation { continuation in
                reply = continuation
                prompted.fulfill()
            }
            try Task.checkCancellation()
            throw CaptureFailure("Uncancelled permission request would have opened a device.")
        })
        let start = Task {
            try await controller.start(directory: directory, source: .microphone, language: "en", liveCaptions: false)
        }
        await fulfillment(of: [prompted], timeout: 4)
        let cancelled = expectation(description: "Stop returns while the OS decision is pending")
        let stop = Task {
            let retained = try await controller.stop()
            cancelled.fulfill()
            return retained
        }
        await fulfillment(of: [cancelled], timeout: 1)
        reply?.resume()
        let retained = try await stop.value
        XCTAssertTrue(retained.isEmpty)
        do { try await start.value; XCTFail("Cancelled startup must fail.") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(controller.isRecording)
        XCTAssertNil(controller.errorMessage)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @MainActor
    func testImportedSourceFailsBeforePromptingAndControllerCanStopIdempotently() async throws {
        let controller = CaptureController()
        do {
            try await controller.start(directory: temporaryDirectory(), source: .imported, language: "ko", liveCaptions: true)
            XCTFail("Imported audio cannot start an input capture.")
        } catch {
            XCTAssertFalse(controller.isRecording)
            XCTAssertNotNil(controller.errorMessage)
        }
        let assets = try await controller.stop()
        XCTAssertTrue(assets.isEmpty)
    }
}

private final class SpeechWindowDouble: SpeechWindow {
    let callback: (CaptionEvent) -> Void
    var frames = 0
    var ended = false
    init(callback: @escaping (CaptionEvent) -> Void) { self.callback = callback }
    func append(_ buffer: AVAudioPCMBuffer) { frames += Int(buffer.frameLength) }
    func endAudio() { ended = true }
    func cancel() {}
    func emit(_ text: String, final: Bool) {
        callback(CaptionEvent(text: text, start: 0, end: 0.1, isFinal: final, error: nil))
    }
}
