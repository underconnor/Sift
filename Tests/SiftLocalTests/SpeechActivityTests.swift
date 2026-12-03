import AVFoundation
import Foundation
import XCTest
@testable import SiftLocal

final class SpeechActivityTests: XCTestCase {
    func testAnalysisGainHasHeadroomAndACap() throws {
        let quiet: [Float] = [-0.0002, 0.0001]
        let adjusted = try XCTUnwrap(LocalSpeechActivity.analysisSamples(quiet))
        XCTAssertEqual(adjusted[0], quiet[0] * 12, accuracy: 0.0000001)
        XCTAssertEqual(adjusted[1], quiet[1] * 12, accuracy: 0.0000001)
        XCTAssertEqual(quiet, [-0.0002, 0.0001])
        let target = try XCTUnwrap(LocalSpeechActivity.analysisSamples([-0.005, 0.002]))
        XCTAssertEqual(target[0], -0.01, accuracy: 0.0000001)
        XCTAssertEqual(LocalSpeechActivity.analysisSamples([-0.02, 0.01]), [-0.02, 0.01])
        XCTAssertNil(LocalSpeechActivity.analysisSamples([0, 0]))
    }

    func testVeryQuietPublicSpeechReachesTheFileDecoder() async throws {
        guard let path = ProcessInfo.processInfo.environment["SIFT_LOCAL_TEST_FLEURS"] else {
            throw XCTSkip("Set SIFT_LOCAL_TEST_FLEURS to the prepared public FLEURS directory.")
        }
        let root = URL(fileURLWithPath: path)
        for name in ["ko/5012287182929780013-quiet.wav", "ko/13564194454706287497-quiet.wav",
                     "en/17897122138146023259-quiet.wav"] {
            var frames = 0
            _ = try await LocalFileTranscript.transcribe(root.appendingPathComponent(name), startTime: 0) { samples, _, _ in
                frames += samples.count
                return []
            }
            XCTAssertGreaterThan(frames, 2 * 16_000, name)
        }
    }

    func testVeryQuietNoiseAndSilenceStayOutsideTheSpeechGate() async throws {
        let activity = try LocalSpeechActivity()
        var rng: UInt32 = 42
        var noise: [Float] = []
        for i in 0..<(6 * 16_000) {
            rng = rng &* 1664525 &+ 1013904223
            let random = Float(rng) / Float(UInt32.max) - 0.5
            let hum = 0.0002 * sin(2 * .pi * 80 * Double(i) / 16_000)
            noise.append(Float(hum) + random * (i % 6400 < 20 ? 0.002 : 0.0004))
        }
        for input in [noise, [Float](repeating: 0, count: noise.count)] {
            let regions = try await activity.regions(in: input)
            XCTAssertTrue(regions.isEmpty)
        }
    }

    func testRoomLikeNoiseWithClicksNeverInvokesSpeechDecoder() async throws {
        let activity = try LocalSpeechActivity()
        let session = LocalCaptionSession(activity: activity) { _ in
            XCTFail("ASR was invoked on steady noise and short transients")
            return [.init(start: 0, end: 1, text: "hallucinated")]
        }
        var rng: UInt32 = 17
        var samples: [Float] = []
        for i in 0..<(6 * 16_000) {
            rng = rng &* 1664525 &+ 1013904223
            let noise = Float(rng) / Float(UInt32.max) - 0.5
            let hum = 0.004 * sin(2 * .pi * 120 * Double(i) / 16_000)
            let click = i % 7501 < 38 ? 0.58 : 0
            samples.append(Float(hum) + (0.004 + Float(click)) * noise)
        }
        for offset in stride(from: 0, to: samples.count, by: 32_000) {
            let update = try await session.append(samples: Array(samples[offset..<(offset + 32_000)]),
                                                  startTime: Double(offset) / 16_000)
            XCTAssertTrue(try XCTUnwrap(update).provisional.isEmpty)
        }
        let result = try await session.finish()
        XCTAssertTrue(result.confirmed.isEmpty)
        XCTAssertEqual(result.confirmedThrough, 6)
    }

    func testAuthorizedRoomCaptureSkipsEveryDecoderCallWhenProvided() async throws {
        guard let path = ProcessInfo.processInfo.environment["SIFT_LOCAL_TEST_ROOM_CAF"] else {
            throw XCTSkip("Set SIFT_LOCAL_TEST_ROOM_CAF to an explicitly authorized noise-only capture.")
        }
        let activity = try LocalSpeechActivity()
        let session = LocalCaptionSession(activity: activity) { _ in
            XCTFail("Noise reached the speech decoder")
            return []
        }
        var nextFrame = 0
        try await LocalAudioFile.read(URL(fileURLWithPath: path)) { samples, start in
            let firstFrame = Int((start * 16_000).rounded())
            let alreadyRead = max(0, nextFrame - firstFrame)
            for i in stride(from: alreadyRead, to: samples.count, by: 4000) {
                let end = min(samples.count, i + 4000)
                let update = try await session.append(samples: Array(samples[i..<end]), startTime: Double(firstFrame + i) / 16_000)
                XCTAssertTrue(update?.confirmed.isEmpty ?? true)
                XCTAssertTrue(update?.provisional.isEmpty ?? true)
            }
            nextFrame = firstFrame + samples.count
        }
        let tail = try await session.finish()
        XCTAssertTrue(tail.confirmed.isEmpty)
        XCTAssertEqual(try XCTUnwrap(tail.confirmedThrough), Double(nextFrame) / 16_000, accuracy: 0.001)
    }

    func testSpeechNeedsStrongEvidenceAndRetainsWeakerNeighboringWindows() {
        let observations: [LocalSpeechActivity.Observation] = [
            .init(start: 0, end: 16_000, confidence: 0.19),
            .init(start: 8_000, end: 24_000, confidence: 0.55),
            .init(start: 16_000, end: 32_000, confidence: 0.20),
            .init(start: 48_000, end: 64_000, confidence: 0.19)
        ]
        XCTAssertEqual(LocalSpeechActivity.speechRegions(observations, count: 64_000), [0..<36_000])
    }

    func testQuietSpokenKoreanOpensGateWhenFixtureIsProvided() async throws {
        guard let path = ProcessInfo.processInfo.environment["SIFT_LOCAL_TEST_KO_WAV"] else {
            throw XCTSkip("Set SIFT_LOCAL_TEST_KO_WAV to the generated 16 kHz Korean fixture.")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)).map { $0 * 0.02 }
        let gate = try LocalSpeechActivity()
        for offset in stride(from: 0, to: samples.count, by: 32_000) {
            let activity = try await gate.regions(in: Array(samples[offset..<min(samples.count, offset + 32_000)]))
            XCTAssertFalse(activity.isEmpty)
        }
    }
}
