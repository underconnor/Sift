import AVFoundation
import Foundation
import SiftCore
import XCTest
@testable import SiftTranscription

final class ProviderTests: XCTestCase {
    private let key = "fixture-key"
    private let diarized = #"{"text":"수업 시작","duration":0.4,"task":"transcribe","segments":[{"type":"transcript.text.segment","id":"seg1","start":0.1,"end":0.4,"speaker":"A","text":"수업 시작"}]}"#

    // Synthetic PCM only. Two one-second parts exercise upload and timeline boundaries.
    private func recording(seconds: Int = 2, sampleRate: Double = 48000, channels: UInt32 = 2) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(sampleRate) * UInt32(seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<Int(channels) {
            for frame in 0..<Int(frames) {
                buffer.floatChannelData![channel][frame] = Float(0.1 * sin(Double(frame) * 0.04))
            }
        }
        try file.write(from: buffer)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func fixture(_ json: String, status: Int = 200, retryAfter: String = "0") -> (Data, HTTPURLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: URL(string: "https://api.openai.com")!, statusCode: status,
                                         httpVersion: "HTTP/1.1", headerFields: ["Retry-After": retryAfter])!)
    }

    func testDiarizationUsesAudioAndKeepsSpeakersLocalToEachPart() async throws {
        let service = TranscriptionService(chunkSeconds: 1) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
            let data = try XCTUnwrap(request.httpBody)
            let fields = String(decoding: data, as: UTF8.self)
            for field in ["gpt-4o-transcribe-diarize", "diarized_json", "chunking_strategy", "auto", "audio/wav"] {
                XCTAssertTrue(fields.contains(field))
            }
            XCTAssertFalse(fields.contains("secret-reference"))
            XCTAssertFalse(fields.contains(#"name="prompt""#))
            XCTAssertTrue(fields.contains("RIFF"))
            XCTAssertLessThan(data.count, 40_000)
            return self.fixture(self.diarized)
        }
        let original = try recording()
        let before = try Data(contentsOf: original)
        let result = try await service.transcribe(audioURL: original, configuration: .init(
            modelID: "gpt-4o-transcribe-diarize", language: "ko-KR", context: "secret-reference", apiKey: key))
        XCTAssertEqual(result.map(\.text), ["수업 시작", "수업 시작"])
        XCTAssertEqual(result[1].start, 1.1, accuracy: 0.001)
        XCTAssertEqual(result[1].end, 1.4, accuracy: 0.001)
        XCTAssertNotEqual(result[0].speakerID, result[1].speakerID)
        XCTAssertNotNil(result[0].speakerName)
        XCTAssertEqual(try Data(contentsOf: original), before)
    }

    func testDualPassPreservesIndependentReadingsWhenWordsDisagree() async throws {
        let service = TranscriptionService(chunkSeconds: 4) { request in
            let fields = String(decoding: request.httpBody!, as: UTF8.self)
            if fields.contains("diarized_json") { return self.fixture(self.diarized) }
            XCTAssertTrue(fields.contains("\r\n\r\ngpt-transcribe\r\n"))
            XCTAssertTrue(fields.contains("온디바이스"))
            XCTAssertTrue(fields.contains("name=\"languages[]\"\r\n\r\nko\r\n"))
            XCTAssertTrue(fields.contains("name=\"languages[]\"\r\n\r\nen\r\n"))
            XCTAssertFalse(fields.contains(#"name="language""#))
            return self.fixture(#"{"text":"다른 해석","languages":[{"code":"ko"}]}"#)
        }
        let result = try await service.transcribeDetailed(audioURL: recording(), configuration: .init(
            modelID: "sift-dual-pass", language: "en,ko", context: "온디바이스", apiKey: key))
        XCTAssertEqual(result.segments.map(\.text), ["수업 시작"])
        XCTAssertEqual(result.contextualSegments.map(\.text), ["다른 해석"])
        XCTAssertNil(result.contextualSegments.first?.speakerID)
        XCTAssertEqual(result.contextualSegments.first?.start, 0)
        XCTAssertEqual(try XCTUnwrap(result.contextualSegments.first).end, 2, accuracy: 0.001)
    }

    func testFailedContextPassKeepsOriginalAndReturnsSanitizedWarning() async throws {
        let service = TranscriptionService(chunkSeconds: 4) { request in
            if String(decoding: request.httpBody!, as: UTF8.self).contains("diarized_json") {
                return self.fixture(self.diarized)
            }
            return self.fixture(#"{"error":{"message":"private-transcript fixture-key"}}"#, status: 429)
        }
        let result = try await service.transcribeDetailed(audioURL: recording(), configuration: .init(
            modelID: "sift-dual-pass", language: "en", apiKey: key))
        XCTAssertEqual(result.segments.map(\.text), ["수업 시작"])
        XCTAssertTrue(result.contextualSegments.isEmpty)
        XCTAssertTrue(result.isPartial)
        XCTAssertTrue(result.warnings.joined().contains("429"))
        XCTAssertFalse(result.warnings.joined().contains("fixture-key"))
        XCTAssertFalse(result.warnings.joined().contains("private-transcript"))
    }

    func testConvenienceDualPassReturnsOnlyOriginalSpeakerRows() async throws {
        let service = TranscriptionService(chunkSeconds: 4) { request in
            if String(decoding: request.httpBody!, as: UTF8.self).contains("diarized_json") {
                return self.fixture(self.diarized)
            }
            return self.fixture(#"{"text":"alternate wording"}"#)
        }
        let canonical = try await service.transcribe(audioURL: recording(), configuration: .init(
            modelID: "sift-dual-pass", language: "en", apiKey: key))
        XCTAssertEqual(canonical.map(\.text), ["수업 시작"])
        XCTAssertNotNil(canonical.first?.speakerID)
    }

    private actor AttemptCounter {
        var count = 0
        func next() -> Int { count += 1; return count }
    }

    func testSecondPartWithOnlyContextualSpeechIsPartial() async throws {
        let primary = AttemptCounter()
        let service = TranscriptionService(chunkSeconds: 1) { request in
            if String(decoding: request.httpBody!, as: UTF8.self).contains("diarized_json") {
                let call = await primary.next()
                return self.fixture(call == 1 ? self.diarized : #"{"text":"","segments":[]}"#)
            }
            return self.fixture(#"{"text":"contextual speech"}"#)
        }
        let result = try await service.transcribeDetailed(audioURL: recording(), configuration: .init(
            modelID: "sift-dual-pass", language: "en,ko", apiKey: key))
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.segments.map(\.text), ["수업 시작"])
        XCTAssertEqual(result.contextualSegments.count, 2)
        XCTAssertTrue(result.warnings.contains(where: { $0.contains("구간 2의 화자 전사") }))
    }

    func testRetryAdviceRequiresValidDelayAndKnownRateLimit() {
        for header in ["-1", "not-a-date", "1e0", "1.5"] {
            let (body, response) = fixture("{}", status: 503, retryAfter: header)
            XCTAssertNil(ProviderHTTP.retryDelay(response: response, data: body, failedAttempt: 1))
        }
        for status in [500, 502, 504, 429] {
            let (body, response) = fixture("{}", status: status)
            XCTAssertNil(ProviderHTTP.retryDelay(response: response, data: body, failedAttempt: 1))
        }
        let (body, response) = fixture(#"{"error":{"code":"rate_limit_exceeded"}}"#, status: 429, retryAfter: " 5 ")
        XCTAssertEqual(ProviderHTTP.retryDelay(response: response, data: body, failedAttempt: 1), 5)
    }

    func testAudioRequiresRegularFileAndRejectsSymlink() async throws {
        let source = try recording()
        let link = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".caf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        defer { try? FileManager.default.removeItem(at: link) }
        for url in [link, source.deletingLastPathComponent()] {
            do {
                try await AudioParts.read(url: url, seconds: 4) { _ in XCTFail("Unexpected part from invalid input") }
                XCTFail("Expected a regular file")
            } catch { }
        }
    }

    func testSelfContainedAACDecodesOnItsSourceTimeline() async throws {
        let source = try recording(sampleRate: 44_100)
        let output = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: output) }
        let session = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A))
        if #available(macOS 15, *) {
            try await session.export(to: output, as: .m4a)
        } else {
            session.outputURL = output
            session.outputFileType = .m4a
            await session.export()
            XCTAssertEqual(session.status, .completed)
        }
        var parts: [AudioPart] = []
        try await AudioParts.read(url: output, seconds: 5) { parts.append($0) }
        XCTAssertEqual(parts.count, 1)
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(parts.first).duration, 2, accuracy: 0.005)
    }

    func testOpenedAssetStaysWithSelectedFileAndForbidsExternalMedia() async throws {
        let original = try recording()
        let file = try XCTUnwrap(LocalInputFile(url: original))
        defer { try? file.handle.close() }
        let asset = AudioParts.asset(for: file, filenameExtension: "caf")
        XCTAssertEqual(asset.referenceRestrictions, .forbidAll)
        let renamed = original.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".caf")
        try FileManager.default.moveItem(at: original, to: renamed)
        defer { try? FileManager.default.removeItem(at: renamed) }
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 2, accuracy: 0.001)
    }

    func testDecodedPrerollDropsOnlySamplesBeforeTimelineZero() throws {
        XCTAssertEqual(try AudioParts.firstFrame(at: -0.04, count: 1_600), 640)
        XCTAssertEqual(try AudioParts.firstFrame(at: -0.2, count: 1_600), 1_600)
        XCTAssertEqual(try AudioParts.firstFrame(at: 100, count: 1_600), 0)
        XCTAssertThrowsError(try AudioParts.firstFrame(at: .nan, count: 1))
    }

    func testErrorEnvelopeInHTTPSuccessIsNotUsableSpeech() async throws {
        let service = TranscriptionService(chunkSeconds: 5) { _ in
            self.fixture(#"{"error":{"message":"inconsistent success"},"text":"placeholder"}"#)
        }
        do {
            _ = try await service.transcribe(audioURL: recording(), configuration: .init(
                modelID: "gpt-transcribe", language: "en", apiKey: key))
            XCTFail("Contradictory error envelope was accepted as speech")
        } catch {}
    }

    func testQuotedReferenceInPromptPreservesTerminologyBoundaries() async throws {
        let context = "Kotlin \"Flow\"\n코루틴"
        let service = TranscriptionService(chunkSeconds: 5) { request in
            let fields = String(decoding: request.httpBody!, as: UTF8.self)
            let start = try XCTUnwrap(fields.range(of: "name=\"prompt\"\r\n\r\n")?.upperBound)
            let end = try XCTUnwrap(fields[start...].range(of: "\r\n")?.lowerBound)
            let value = try JSONDecoder().decode([String: String].self, from: Data(fields[start..<end].utf8))
            XCTAssertEqual(value["referenceTerminology"], context)
            return self.fixture(#"{"text":"Flow"}"#)
        }
        _ = try await service.transcribe(audioURL: recording(), configuration: .init(modelID: "gpt-transcribe",
            language: "ko", context: context, apiKey: key))
    }

    func testCompletedResponseRejectsIncompleteAssistantMessage() async throws {
        let service = TranscriptionService(chunkSeconds: 5) { _ in
            self.fixture(#"{"status":"completed","output":[{"type":"message","role":"assistant","status":"incomplete","content":[{"type":"output_text","text":"unfinished"}]}]}"#)
        }
        do {
            _ = try await service.summarize(segments: [.init(start: 0, end: 1, text: "Hello")], context: "", apiKey: key)
            XCTFail("Incomplete assistant message was accepted")
        } catch {}
    }

    func testLongSourceExceedingUploadLimitBecomesIndependentlyBoundedWaves() async throws {
        let audioURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: audioURL) }
        do {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: audioURL, settings: settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
            buffer.frameLength = 48_000
            buffer.floatChannelData![0].update(repeating: 0, count: 48_000)
            for _ in 0..<241 { try file.write(from: buffer) }
        }
        let originalSize = try audioURL.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        XCTAssertGreaterThan(originalSize, 25_000_000)
        var starts: [Double] = []
        var durations: [Double] = []
        try await AudioParts.read(url: audioURL, seconds: AudioParts.maximumSeconds) { part in
            XCTAssertLessThan(part.wav.count, 25_000_000)
            XCTAssertEqual(String(decoding: part.wav.prefix(4), as: UTF8.self), "RIFF")
            XCTAssertEqual(String(decoding: part.wav[8..<12], as: UTF8.self), "WAVE")
            starts.append(part.start)
            durations.append(part.duration)
        }
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(try XCTUnwrap(starts.last), 240, accuracy: 0.002)
        XCTAssertEqual(durations.reduce(0, +), 241, accuracy: 0.002)
    }

    func testTransientServerFailureRetriesAndQuotaFailureStops() async throws {
        let url = try recording()
        let config = TranscriptionConfiguration(modelID: "gpt-transcribe", language: "auto", apiKey: key)
        let transient = AttemptCounter()
        let service = TranscriptionService(chunkSeconds: 5) { _ in
            if await transient.next() == 1 { return self.fixture("unavailable", status: 503) }
            return self.fixture(#"{"text":"recovered"}"#)
        }
        let text = try await service.transcribe(audioURL: url, configuration: config)
        XCTAssertEqual(text.first?.text, "recovered")
        let quota = AttemptCounter()
        let limited = TranscriptionService(chunkSeconds: 5) { _ in
            _ = await quota.next()
            return self.fixture(#"{"error":{"code":"insufficient_quota","message":"private"}}"#, status: 429)
        }
        do {
            _ = try await limited.transcribe(audioURL: url, configuration: config)
            XCTFail("Permanent quota error accepted")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("429"))
        }
        let count = await quota.count
        XCTAssertEqual(count, 1)
    }

    func testLaterPrimaryFailureReturnsEarlierAudioEvidenceAndWarning() async throws {
        let calls = AttemptCounter()
        let service = TranscriptionService(chunkSeconds: 1) { _ in
            if await calls.next() == 1 { return self.fixture(self.diarized) }
            return self.fixture("private", status: 400)
        }
        let result = try await service.transcribeDetailed(audioURL: recording(), configuration: .init(
            modelID: "gpt-4o-transcribe-diarize", language: "ko", apiKey: key))
        XCTAssertEqual(result.segments.map(\.text), ["수업 시작"])
        XCTAssertTrue(result.warnings.joined().contains("400"))
        XCTAssertTrue(result.isPartial)
        XCTAssertFalse(result.warnings.joined().contains("private"))
    }

    func testRetriesHaveAnAttemptAndDelayCeiling() async throws {
        let url = try recording()
        for (header, limit) in [("0", 3), ("86400", 1)] {
            let counter = AttemptCounter()
            let service = TranscriptionService(chunkSeconds: 5) { _ in
                _ = await counter.next()
                return self.fixture("{}", status: 503, retryAfter: header)
            }
            do {
                _ = try await service.transcribe(audioURL: url, configuration: .init(
                    modelID: "gpt-transcribe", language: "auto", apiKey: key))
                XCTFail("Expected a provider failure")
            } catch { XCTAssertTrue(error.localizedDescription.contains("503")) }
            let count = await counter.count
            XCTAssertEqual(count, limit)
        }
    }

    func testConfigurationRejectsInvalidFieldsBeforeUploadAndRedactsDescriptions() async throws {
        let service = TranscriptionService(chunkSeconds: 4) { _ in
            XCTFail("Malformed configuration must fail before upload")
            return self.fixture(#"{"text":"unexpected"}"#)
        }
        let url = try recording()
        let inputs = [
            TranscriptionConfiguration(modelID: "missing-model", language: "ko", apiKey: key),
            .init(modelID: "gpt-transcribe", language: "english", apiKey: key),
            .init(modelID: "gpt-transcribe", language: "ko", apiKey: "invalid\nkey")
        ]
        for input in inputs {
            do {
                _ = try await service.transcribe(audioURL: url, configuration: input)
                XCTFail("Expected validation failure")
            } catch { XCTAssertFalse(error.localizedDescription.contains(key)) }
        }
        let redacted = TranscriptionConfiguration(modelID: "gpt-transcribe", language: "ko", context: "sensitive-topic", apiKey: key)
        XCTAssertFalse(String(reflecting: redacted).contains(key))
        XCTAssertFalse(String(describing: redacted).contains("sensitive-topic"))
        XCTAssertThrowsError(try SecureKeyStore.save("\r\n"))
    }

    func testCompatibilityModelsSelectOnlySupportedFields() async throws {
        let url = try recording()
        for model in ["whisper-1", "gpt-4o-transcribe", "gpt-4o-mini-transcribe"] {
            let service = TranscriptionService(chunkSeconds: 5) { req in
                let fields = String(decoding: req.httpBody!, as: UTF8.self)
                XCTAssertTrue(fields.contains("\r\n\r\n\(model)\r\n"))
                XCTAssertTrue(fields.contains("name=\"language\"\r\n\r\nen\r\n"))
                XCTAssertTrue(fields.contains("Sift"))
                XCTAssertFalse(fields.contains("chunking_strategy"))
                if model == "whisper-1" {
                    XCTAssertTrue(fields.contains("verbose_json"))
                    XCTAssertTrue(fields.contains("timestamp_granularities[]"))
                    return self.fixture(#"{"task":"transcribe","text":"Sift","duration":2,"language":"english","segments":[{"id":0,"start":0.3,"end":1.3,"text":"Sift"}]}"#)
                }
                XCTAssertFalse(fields.contains("timestamp_granularities"))
                return self.fixture(#"{"text":"Sift"}"#)
            }
            let result = try await service.transcribe(audioURL: url, configuration: .init(
                modelID: model, language: "en-US", context: "Sift", apiKey: key))
            XCTAssertEqual(result.first?.start, model == "whisper-1" ? 0.3 : 0)
            XCTAssertEqual(try XCTUnwrap(result.first).end, model == "whisper-1" ? 1.3 : 2, accuracy: 0.001)
            XCTAssertNil(result.first?.speakerName)
        }
    }

    func testInvalidResponseAndImpossibleTimeRangesFail() async throws {
        let url = try recording()
        for json in ["{}", #"{"text":"orphan"}"#, #"{"text":"bad","segments":[{"text":"bad","speaker":"A","start":3.0,"end":1.0}]}"#] {
            let service = TranscriptionService(chunkSeconds: 5) { _ in self.fixture(json) }
            do {
                _ = try await service.transcribe(audioURL: url, configuration: .init(
                    modelID: "gpt-4o-transcribe-diarize", language: "auto", apiKey: key))
                XCTFail("Unexpected transcript for malformed response")
            } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        }
    }

    func testProviderTimeRoundingClampsAtEndOfSourcePart() async throws {
        let service = TranscriptionService(chunkSeconds: 5) { _ in
            self.fixture(#"{"text":"ending","segments":[{"speaker":"A","text":"ending","start":1.5,"end":2.4}]}"#)
        }
        let result = try await service.transcribe(audioURL: recording(), configuration: .init(
            modelID: "gpt-4o-transcribe-diarize", language: "ko", apiKey: key))
        let span = try XCTUnwrap(result.first)
        XCTAssertEqual(span.start, 1.5, accuracy: 0.001)
        XCTAssertEqual(span.end, 2, accuracy: 0.001)
    }

    func testLegacyRequestsDiscloseUnusedContextAndMixedLanguageHints() async throws {
        let service = TranscriptionService(chunkSeconds: 5) { request in
            let body = String(decoding: request.httpBody!, as: UTF8.self)
            XCTAssertFalse(body.contains(#"name="language""#))
            XCTAssertFalse(body.contains(#"name="prompt""#))
            return self.fixture(self.diarized)
        }
        let result = try await service.transcribeDetailed(audioURL: recording(), configuration: .init(
            modelID: "gpt-4o-transcribe-diarize", language: "en,ko", context: "Reference only", apiKey: key))
        XCTAssertFalse(result.isPartial)
        XCTAssertTrue(result.warnings.joined().contains("언어"))
        XCTAssertTrue(result.warnings.joined().contains("참고"))
    }

    func testSummaryUsesResponsesOutputAndKeepsReferencesInUserInput() async throws {
        let service = TranscriptionService(summaryModelID: "gpt-4.1-mini", chunkSeconds: 2) { req in
            XCTAssertEqual(req.url?.path, "/v1/responses")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: req.httpBody!) as? [String: Any])
            XCTAssertEqual(body["store"] as? Bool, false)
            XCTAssertEqual(body["model"] as? String, "gpt-4.1-mini")
            let instructions = try XCTUnwrap(body["instructions"] as? String)
            XCTAssertFalse(instructions.contains("rare term"))
            XCTAssertFalse(instructions.contains("heard words"))
            let input = try XCTUnwrap(body["input"] as? String)
            XCTAssertTrue(input.contains("rare term"))
            XCTAssertTrue(input.contains("heard words"))
            XCTAssertTrue(input.contains("Fixture Lecturer"))
            return self.fixture(#"{"id":"r","object":"response","status":"completed","output":[{"type":"reasoning","summary":[]},{"type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"요약","annotations":[]}]}]}"#)
        }
        let summary = try await service.summarize(segments: [.init(start: 0, end: 3, speakerName: "Fixture Lecturer", text: "heard words")],
                                                  context: "rare term", apiKey: key)
        XCTAssertEqual(summary, "요약")
    }

    func testIncompleteSummaryAndReferenceOnlyRequestFail() async throws {
        let segment = TranscriptSegment(start: 0, end: 1, text: "회의")
        let service = TranscriptionService(chunkSeconds: 5) { _ in
            self.fixture(#"{"status":"incomplete","output":[{"type":"message","content":[{"type":"output_text","text":"partial"}]}]}"#)
        }
        do {
            _ = try await service.summarize(segments: [segment], context: "", apiKey: key)
            XCTFail("Incomplete summary accepted")
        } catch {}
        let neverUpload = TranscriptionService(chunkSeconds: 5) { _ in
            XCTFail("Empty transcript was sent"); return self.fixture("{}")
        }
        do {
            _ = try await neverUpload.summarize(segments: [], context: "Reference alone", apiKey: key)
            XCTFail("Reference-only input accepted")
        } catch {}
    }
}
