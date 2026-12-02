import AVFoundation
import Foundation
import XCTest
@testable import SiftLocal

final class LocalFileTests: XCTestCase {
    func testFileRecoverySendsRejectedAudioToDecoderOnlyWhenRequested() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        do {
            let writer = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
            buffer.frameLength = 48_000
            for i in 0..<48_000 {
                buffer.floatChannelData![0][i] = 0.004 * sin(2 * .pi * 120 * Float(i) / 16_000)
            }
            try writer.write(from: buffer)
        }
        let normal = try await LocalFileTranscript.transcribe(url, startTime: 1) { _, _, _ in
            XCTFail("The hum should not reach the decoder in the default mode")
            return []
        }
        XCTAssertTrue(normal.isEmpty)
        var decodedCount = 0
        let recovery = try await LocalFileTranscript.transcribe(url, startTime: 1, useSpeechDetection: false) { pcm, offset, _ in
            decodedCount += 1
            XCTAssertEqual(pcm.count, 32_000)
            XCTAssertEqual(offset, 1, accuracy: 0.0001)
            XCTAssertGreaterThan(pcm.map(abs).max() ?? 0, 0.003)
            return [.init(group: UUID(), start: offset, end: offset + 2, text: "fixture result")]
        }
        XCTAssertEqual(decodedCount, 1)
        XCTAssertEqual(recovery.map(\.text), ["fixture result"])
    }

    func testFileReaderSeeksToCutAndOverlapsWindowsInAbsoluteTime() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        do {
            let writer = try AVAudioFile(forWriting: url, settings: format.settings)
            let second = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
            second.frameLength = 16_000
            for i in 0..<60 {
                second.floatChannelData![0].update(repeating: Float(i) / 100, count: 16_000)
                try writer.write(from: second)
            }
        }
        var observations: [(Double, Float, Int)] = []
        try await LocalAudioFile.read(url, startTime: 28.5) { pcm, offset in
            observations.append((offset, pcm[0], pcm.count))
        }
        XCTAssertEqual(observations.count, 2)
        guard observations.count == 2 else { return }
        XCTAssertEqual(observations[0].0, 28.5, accuracy: 0.0001)
        XCTAssertEqual(observations[0].1, 0.28, accuracy: 0.001)
        XCTAssertEqual(observations[0].2, 25 * 16_000)
        XCTAssertEqual(observations[1].0, 48.5, accuracy: 0.0001)
        XCTAssertEqual(observations[1].1, 0.48, accuracy: 0.001)
        XCTAssertEqual(observations[1].2, 184_000)
        try await LocalAudioFile.read(url, startTime: 60) { _, _ in XCTFail("EOF has no remaining tail") }
    }

    func testLongDigitalSilenceSeparatesSpeechWithoutDroppingQuietUtterances() {
        let voiced = [Float](repeating: 0.00003, count: 8000)
        let silence = [Float](repeating: 0, count: 48_000)
        let samples = silence + voiced + silence + voiced + silence
        let ranges = LocalAudioFile.speechRanges(in: samples)
        XCTAssertEqual(ranges.count, 2)
        guard ranges.count == 2 else { return }
        XCTAssertTrue(ranges[0].contains(48_000) && ranges[0].contains(55_999))
        XCTAssertTrue(ranges[1].contains(104_000) && ranges[1].contains(111_999))
        XCTAssertLessThan(ranges[0].upperBound, ranges[1].lowerBound)
        XCTAssertEqual(LocalAudioFile.speechRanges(in: silence), [])
        XCTAssertEqual(LocalAudioFile.speechRanges(in: voiced), [voiced.indices])
    }

    func testOverlapKeepsWholeBoundaryWordOnceDespiteTimestampJitter() {
        var transcript = LocalFileTranscript()
        let first = UUID()
        let second = UUID()
        transcript.append([
            .init(group: first, start: 19, end: 20, text: "Start"),
            .init(group: first, start: 22.1, end: 22.6, text: " the"),
            .init(group: first, start: 24.6, end: 25, text: " micro"),
        ], start: 0, end: 25)
        transcript.append([
            .init(group: second, start: 22.4, end: 22.9, text: " The"),
            .init(group: second, start: 24.6, end: 25.25, text: " microphone"),
            .init(group: second, start: 25.3, end: 26, text: " now."),
        ], start: 20, end: 27)
        let rows = transcript.finish()
        XCTAssertEqual(rows.map(\.text).joined(separator: " "), "Start the microphone now.")
        XCTAssertEqual(rows.first?.start, 19)
        XCTAssertEqual(rows.last?.end, 26)
    }
}
