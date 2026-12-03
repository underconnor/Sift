import AVFoundation
import Foundation
import SiftCore
import WhisperKit
import XCTest
@testable import SiftLocal

final class InstalledSpeechTests: XCTestCase {
    func testFinishingPublicLiveSpeechPreservesTheAgreedEnding() async throws {
        guard let path = ProcessInfo.processInfo.environment["SIFT_LOCAL_TEST_FLEURS"] else {
            throw XCTSkip("Set SIFT_LOCAL_TEST_FLEURS to the prepared public FLEURS directory.")
        }
        let file = URL(fileURLWithPath: path).appendingPathComponent("ko/5681216825900757077.wav")
        let engine = LocalTranscriptionEngine()
        let session = try await engine.makeSession(modelID: "openai_whisper-large-v3-v20240930_626MB", language: "ko")
        var confirmed: [TranscriptSegment] = []
        var provisional: [TranscriptSegment] = []
        try await LocalAudioFile.read(file) { samples, start in
            for i in stride(from: 0, to: samples.count, by: 8000) {
                let end = min(samples.count, i + 8000)
                if let update = try await session.append(samples: Array(samples[i..<end]), startTime: start + Double(i) / 16_000) {
                    confirmed += update.confirmed
                    provisional = update.provisional
                }
            }
        }
        let visible = (confirmed + provisional).map(\.text)
        XCTAssertTrue(visible.last?.hasSuffix("어울립니다.") == true)
        let final = try await session.finish()
        XCTAssertEqual((confirmed + final.confirmed).map(\.text), visible)
    }

    func testShortTailDecisionRequiresWordAlignmentOfTheWholePrefix() async throws {
        func row(_ text: String, _ start: Float, _ end: Float) -> TranscriptionSegment {
            let tokens = text.split(separator: " ")
            let step = (end - start) / Float(tokens.count)
            let words = tokens.enumerated().map { index, token in
                WordTiming(word: " " + token, tokens: [index], start: start + Float(index) * step,
                           end: start + Float(index + 1) * step, probability: 1)
            }
            return TranscriptionSegment(start: start, end: end, text: text, words: words)
        }
        let introduction = row(" We agreed.", 0, 2)
        let preceding = row(" Finish the report by Friday.", 2, 6)
        let spokenTail = row(" Thank you.", 6, 6.7)
        let decoded = [introduction, preceding, spokenTail]
        var unaligned = introduction
        unaligned.words = nil
        for (aligned, retainTail) in [(decoded, true), ([introduction, preceding], false),
                                      ([preceding], true), ([introduction, row(" Finish by Thursday.", 2, 6)], true),
                                      ([unaligned, preceding], true)] {
            var checked = false
            let result = try await LocalWhisperRuntime.checkShortTail(decoded, duration: 7) {
                checked = true
                return aligned
            }
            XCTAssertTrue(checked, "The synthetic timing must exercise the alignment branch.")
            XCTAssertEqual(result, retainTail ? decoded : [introduction, preceding])
        }
        let single = try await LocalWhisperRuntime.checkShortTail([spokenTail], duration: 7) {
            XCTFail("A standalone sign-off should not trigger a tail check.")
            return []
        }
        XCTAssertEqual(single, [spokenTail])

        let prior = row(" We have an agreement.", 0, 2.8)
        let extra = row(" Take care.", 2.8, 4)
        let candidate = [prior, extra]
        let quietEnding = [Float](repeating: 0.04, count: 48_000) + [Float](repeating: 0.0003, count: 16_000)
        let quieter = try await LocalWhisperRuntime.checkShortTail(candidate, duration: 4, samples: quietEnding) { [prior] }
        XCTAssertEqual(quieter, [prior])
        let alignedSpeech = try await LocalWhisperRuntime.checkShortTail(candidate, duration: 4, samples: quietEnding) { candidate }
        XCTAssertEqual(alignedSpeech, candidate)
        let distant = row(prior.text, 0, 2.2)
        let uncertain = try await LocalWhisperRuntime.checkShortTail(candidate, duration: 4, samples: quietEnding) { [distant] }
        XCTAssertEqual(uncertain, candidate)
        let voiced = try await LocalWhisperRuntime.checkShortTail(candidate, duration: 4, samples: .init(repeating: 0.04, count: 64_000)) {
            XCTFail("Sustained audio should preserve the longer tail without a second decode.")
            return [prior]
        }
        XCTAssertEqual(voiced, candidate)
    }

    func testWordAlignmentChecksShortTailAgainstPublicSpeechFixtures() async throws {
        guard let jfk = ProcessInfo.processInfo.environment["SIFT_LOCAL_TEST_MIXED_SYSTEM_CAF"] else {
            throw XCTSkip("Set the authorized public JFK system playback fixture.")
        }
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Sift/Models/openai_whisper-large-v3-v20240930_626MB")
        let runtime = try await LocalWhisperRuntime(folder: folder)
        var window: [Float] = []
        try await LocalAudioFile.read(URL(fileURLWithPath: jfk)) { samples, start in
            if start == 0, samples.count >= 260_000 { window = Array(samples[72_000..<260_000]) }
        }
        XCTAssertEqual(window.count, 188_000, "Expected the recorded 4.50–16.25 second playback window.")
        let passage = try await runtime.decode(window, language: "en", context: "").map(\.text).joined(separator: " ")
        XCTAssertTrue(passage.hasSuffix("what you can do for your country."), "The playback gained an unsupported sign-off.")
    }

    func testGeneratedSpokenSignoffIsPreserved() async throws {
        guard let spokenThanks = ProcessInfo.processInfo.environment["SIFT_LOCAL_TEST_THANKS_WAV"] else {
            throw XCTSkip("Set the generated spoken sign-off fixture.")
        }
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Sift/Models/openai_whisper-large-v3-v20240930_626MB")
        let runtime = try await LocalWhisperRuntime(folder: folder)
        var signoff = ""
        try await LocalAudioFile.read(URL(fileURLWithPath: spokenThanks)) { samples, _ in
            signoff += try await runtime.decode(samples, language: "en", context: "").map(\.text).joined(separator: " ")
        }
        XCTAssertTrue(signoff.lowercased().contains("thank you"), "The genuine sign-off must remain.")
        let file = try await LocalFileTranscript.transcribe(URL(fileURLWithPath: spokenThanks), startTime: 0) { samples, offset, align in
            try await runtime.alignedFileSpan(samples, language: "en", context: "", offset: offset, alignWords: align)
        }
        XCTAssertTrue(file.map(\.text).joined(separator: " ").lowercased().contains("thank you"))
    }

    func testDefaultFileTranscriptionReturnsNoRowsForAuthorizedRoomNoise() async throws {
        guard let path = ProcessInfo.processInfo.environment["SIFT_LOCAL_TEST_ROOM_CAF"] else {
            throw XCTSkip("Set SIFT_LOCAL_TEST_ROOM_CAF to the authorized noise-only capture.")
        }
        let engine = LocalTranscriptionEngine()
        let rows = try await engine.transcribeFile(audioURL: URL(fileURLWithPath: path),
                                                 modelID: "openai_whisper-large-v3-v20240930_626MB", language: "ko")
        XCTAssertTrue(rows.isEmpty)
    }

    /// Replay the explicit speaker-to-microphone QA recording containing the two Korean fixture sentences.
    func testKnownSpeechFollowedByRoomNoiseWhenProvided() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SIFT_LOCAL_TEST_SPEECH_THEN_ROOM_CAF"],
              let end = env["SIFT_LOCAL_TEST_SPEECH_END"].flatMap(Double.init) else {
            throw XCTSkip("Set the authorized speech-then-room fixture and its measured speech end in seconds.")
        }
        let engine = LocalTranscriptionEngine()
        let model = "openai_whisper-large-v3-v20240930_626MB"
        let session = try await engine.makeSession(modelID: model, language: "ko")
        var committed: [TranscriptSegment] = []
        var lateRows = 0
        var visible = false
        var nextFrame = 0
        let expected = "안녕하세요오늘회의에서는다음학기수업일정과녹음내용을확인합니다다음회의는금요일오전입니다"
        try await LocalAudioFile.read(URL(fileURLWithPath: path)) { samples, start in
            let first = Int((start * 16_000).rounded())
            for i in stride(from: max(0, nextFrame - first), to: samples.count, by: 4000) {
                let limit = min(samples.count, i + 4000)
                guard let update = try await session.append(samples: Array(samples[i..<limit]), startTime: Double(first + i) / 16_000)
                else { continue }
                committed += update.confirmed
                let returned = update.provisional + update.confirmed
                if !returned.isEmpty { visible = true }
                if Double(first + limit) / 16_000 > end + 3 {
                    lateRows += returned.filter {
                        let text = $0.text.filter(\.isLetter)
                        return $0.start > end + 1 || text.isEmpty || !expected.contains(text)
                    }.count
                }
            }
            nextFrame = first + samples.count
        }
        committed += try await session.finish().confirmed
        XCTAssertTrue(visible)
        XCTAssertEqual(lateRows, 0, "Unexpected captions appeared during the trailing room-noise interval.")
        let live = committed.map(\.text).joined().filter(\.isLetter)
        XCTAssertTrue(live == expected, "The finalized live transcript differs from the two fixture sentences.")
        XCTAssertTrue(committed.allSatisfy { $0.text.contains(where: \.isLetter) && $0.end <= end + 1.5 })
        let saved = try await engine.transcribeFile(audioURL: URL(fileURLWithPath: path), modelID: model, language: "ko")
        XCTAssertTrue(saved.map(\.text).joined().filter(\.isLetter) == expected, "The file transcript differs from the fixture.")
        XCTAssertTrue(saved.allSatisfy { $0.text.contains(where: \.isLetter) && $0.end <= end + 1.5 })
    }

    /// Supply the generated Korean meeting fixture and public WhisperKit JFK WAV described in the worker report.
    /// This check only opens an installed model and never initiates a model download.
    func testKoreanBeforeStopAndEnglishFileWithInstalledTurbo() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let koPath = env["SIFT_LOCAL_TEST_KO_WAV"], let enPath = env["SIFT_LOCAL_TEST_EN_WAV"] else {
            throw XCTSkip("Set SIFT_LOCAL_TEST_KO_WAV and SIFT_LOCAL_TEST_EN_WAV to run installed model inference.")
        }
        let models = env["SIFT_LOCAL_TEST_MODELS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let engine = LocalTranscriptionEngine(modelsDirectory: models)
        let model = "openai_whisper-large-v3-v20240930_626MB"
        let session = try await engine.makeSession(modelID: model, language: "ko")
        let input = try AVAudioFile(forReading: URL(fileURLWithPath: koPath), commonFormat: .pcmFormatFloat32, interleaved: false)
        XCTAssertEqual(input.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(input.processingFormat.channelCount, 1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8000))
        var firstTextAt: Double?
        var final: [TranscriptSegment] = []
        while input.framePosition < input.length {
            let sourceTime = Double(input.framePosition) / 16_000
            try input.read(into: buffer, frameCount: 8000)
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))
            if let update = try await session.append(samples: samples, startTime: sourceTime) {
                if firstTextAt == nil, !(update.confirmed + update.provisional).isEmpty {
                    firstTextAt = Double(input.framePosition) / 16_000
                }
                final += update.confirmed
            }
        }
        XCTAssertLessThan(try XCTUnwrap(firstTextAt), Double(input.length) / 16_000)
        final += try await session.finish().confirmed
        XCTAssertTrue(final.map(\.text).joined().contains("금요일"))
        let english = try await engine.transcribeFile(audioURL: URL(fileURLWithPath: enPath), modelID: model, language: "en")
        XCTAssertTrue(english.map(\.text).joined(separator: " ").lowercased().contains("what you can do for your country"))
    }
}
