import AVFoundation
import Foundation
import SiftCore
import XCTest
@testable import SiftTranscription

final class CloudProviderTests: XCTestCase {
    private func library() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func audio(in root: URL, seconds: Int) throws -> URL {
        let url = root.appendingPathComponent("synthetic.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * 16000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        buffer.floatChannelData![0].initialize(repeating: 0.01, count: Int(frames))
        try file.write(from: buffer)
        return url
    }
    private func response(_ request: URLRequest, _ json: String, status: Int = 200) -> (Data, HTTPURLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                         headerFields: ["Retry-After":"0"])!)
    }
    private let turn = #"{"metadata":{"duration":1},"results":{"channels":[{"alternatives":[{"transcript":"hello"}]}],"utterances":[{"start":0.2,"end":0.7,"transcript":"hello","speaker":0}]}}"#
    private let segments = [TranscriptSegment(start: 1, end: 2, text: "예제")]

    func testDeepgramBilingualUploadAndProviderMeasuredUsage() async throws {
        let root = try library(), ledger = CloudUsageLedger(rootURL: root)
        let service = CloudInferenceService(ledger: ledger, preferences: .init(), chunkSeconds: 1) { request in
            XCTAssertEqual(request.url?.host, "api.deepgram.com")
            XCTAssertEqual(request.url?.path, "/v1/listen")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Token demo")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
            XCTAssertEqual(request.httpBody?.prefix(4), Data("RIFF".utf8))
            let params = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(params.filter { $0.name == "language_hint" }.compactMap(\.value), ["ko", "en"])
            XCTAssertTrue(params.contains(.init(name: "diarize_model", value: "v2")))
            XCTAssertTrue(params.contains(.init(name: "mip_opt_out", value: "true")))
            return self.response(request, self.turn)
        }
        let result = try await service.transcribe(audioURL: audio(in: root, seconds: 2), recordingID: UUID(),
                                                  presetID: "nova-3-multilingual", language: "ko,en", apiKey: "demo")
        XCTAssertEqual(result.segments.map(\.start), [0.2, 1.2])
        XCTAssertNotEqual(result.segments[0].speakerID, result.segments[1].speakerID)
        let month = try ledger.snapshot()
        XCTAssertEqual(month.entries.count, 2)
        XCTAssertTrue(month.entries.allSatisfy { $0.status == .reported && $0.audioSeconds == 1 })
        XCTAssertEqual(month.estimatedUSD, 0.0052 * 2 / 60, accuracy: 0.000000003)
    }

    func testTextSummaryUsesAnthropicKeyAndReconcilesUsage() async throws {
        let ledger = CloudUsageLedger(rootURL: try library())
        let service = CloudInferenceService(ledger: ledger, preferences: .init(), chunkSeconds: 1) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "demo")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            XCTAssertEqual(payload["model"] as? String, "claude-sonnet-5-5")
            XCTAssertEqual(payload["max_tokens"] as? Int, 4096)
            XCTAssertNil(payload["tools"])
            return self.response(request, #"{"type":"message","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"{\"title\":\"회의\",\"summary\":\"요약\"}"}],"usage":{"input_tokens":10000,"output_tokens":1000}}"#)
        }
        let result = try await service.summarize(recordingID: UUID(), presetID: "claude-sonnet-5-5", segments: segments, apiKey: "demo")
        XCTAssertEqual(result.generatedTitle, "회의")
        XCTAssertEqual(result.summary, "요약")
        let entry = try XCTUnwrap(ledger.snapshot().entries.first)
        XCTAssertEqual(entry.estimatedUSD, 0.03, accuracy: 0.000000001)
        XCTAssertEqual(entry.inputTokens, 10000)
        XCTAssertEqual(entry.status, .reported)
    }

    func testZeroCallLimitBlocksEvenTheFirstSummaryWithoutSending() async throws {
        let ledger = CloudUsageLedger(rootURL: try library())
        let preferences = try JSONDecoder().decode(CloudPreferences.self, from: Data(#"{"monthlyCallLimit":0}"#.utf8))
        let service = CloudInferenceService(ledger: ledger, preferences: preferences, chunkSeconds: 60) { _ in
            XCTFail("Limit zero must not reach transport")
            throw CancellationError()
        }
        do {
            _ = try await service.summarize(recordingID: UUID(), presetID: "gpt-6-luna",
                segments: [.init(start: 0, end: 1, text: "Test")], apiKey: "demo")
            XCTFail("Request should be blocked")
        } catch { XCTAssertTrue(error is CloudUsageError) }
        XCTAssertTrue(try ledger.snapshot().entries.isEmpty)
    }

    func testDualPassLimitIncludesDistinctRequestsAndBlocksRetryBeforeTransmission() async throws {
        let root = try library(), ledger = CloudUsageLedger(rootURL: root)
        var preferences = CloudPreferences()
        preferences.monthlyCallLimit = 2
        let service = CloudInferenceService(ledger: ledger, preferences: preferences, chunkSeconds: 1) { request in
            let count = try ledger.snapshot().entries.count
            if count == 1 {
                return self.response(request, #"{"text":"original","segments":[{"start":0,"end":1,"text":"original","speaker":"A"}]}"#)
            }
            XCTAssertEqual(count, 2)
            return self.response(request, "{}", status: 503)
        }
        let result = try await service.transcribe(audioURL: audio(in: root, seconds: 1), recordingID: UUID(),
                                                  presetID: "sift-dual-pass", language: "ko", apiKey: "demo")
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.segments.first?.text, "original")
        XCTAssertTrue(result.warnings.contains { $0.contains("호출 한도") })
        let entries = try ledger.snapshot().entries
        XCTAssertEqual(Set(entries.map(\.modelID)), ["gpt-4o-transcribe-diarize", "gpt-transcribe"])
        XCTAssertEqual(entries.filter { $0.status == .uncertain }.count, 1)
    }

    func testCancelledSecondUploadKeepsEarlierSpeechAndUncertainUsage() async throws {
        let root = try library(), ledger = CloudUsageLedger(rootURL: root)
        let service = CloudInferenceService(ledger: ledger, preferences: .init(), chunkSeconds: 1) { request in
            if try ledger.snapshot().entries.count == 2 {
                withUnsafeCurrentTask { $0?.cancel() }
                throw CancellationError()
            }
            return self.response(request, self.turn)
        }
        let url = try audio(in: root, seconds: 2)
        let result = try await Task {
            try await service.transcribe(audioURL: url, recordingID: UUID(), presetID: "nova-3", language: "ko", apiKey: "demo")
        }.value
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.segments.map(\.text), ["hello"])
        XCTAssertEqual(try ledger.snapshot().entries.filter { $0.status == .uncertain }.count, 1)
    }

    func testRefusalAndWrongCapabilityNeverBecomeSummaries() async throws {
        let ledger = CloudUsageLedger(rootURL: try library())
        let service = CloudInferenceService(ledger: ledger, preferences: .init(), chunkSeconds: 1) { request in
            self.response(request, #"{"type":"message","role":"assistant","stop_reason":"refusal","content":[{"type":"text","text":"private"}]}"#)
        }
        for preset in ["nova-3", "claude-sonnet-5-5"] {
            do { _ = try await service.summarize(recordingID: UUID(), presetID: preset, segments: segments, apiKey: "demo"); XCTFail() }
            catch { XCTAssertFalse(error.localizedDescription.contains("private")) }
        }
        XCTAssertEqual(try ledger.snapshot().entries.count, 1)
    }
    func testOpenAIStructuredSummaryPreservesCacheAndReasoningUsage() async throws {
        let ledger = CloudUsageLedger(rootURL: try library())
        let service = CloudInferenceService(ledger: ledger, preferences: .init(), chunkSeconds: 1) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer demo")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            XCTAssertEqual(body["store"] as? Bool, false)
            XCTAssertEqual(body["model"] as? String, "gpt-6-luna")
            return self.response(request, #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"summary\":\"saved\",\"title\":\"Note\"}"}]}],"usage":{"input_tokens":10000,"input_tokens_details":{"cached_tokens":2000,"cache_write_tokens":1000},"output_tokens":1000,"output_tokens_details":{"reasoning_tokens":100}}}"#)
        }
        let result = try await service.summarize(recordingID: UUID(), presetID: "gpt-6-luna", segments: segments, apiKey: "demo")
        XCTAssertEqual(result.generatedTitle, "Note")
        let entry = try XCTUnwrap(ledger.snapshot().entries.first)
        XCTAssertEqual(entry.status, .reported)
        XCTAssertEqual(entry.outputTokens, 1000)
        XCTAssertEqual(entry.estimatedUSD, 0.001345, accuracy: 0.000000002)
    }

    func testCorruptLedgerPreventsUploadAndIsNotReplaced() async throws {
        let root = try library(), ledger = CloudUsageLedger(rootURL: root)
        let preset = try XCTUnwrap(CloudCatalog.preset(id: "gpt-transcribe"))
        _ = try ledger.reserve(recordingID: UUID(), preset: preset, modelID: preset.modelID, estimatedUSD: 0.01, callLimit: nil)
        let dir = root.appendingPathComponent("CloudUsage")
        let ledgerFile = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let corruption = Data("broken".utf8)
        try corruption.write(to: ledgerFile)
        let service = CloudInferenceService(ledger: ledger, preferences: .init(), chunkSeconds: 1) { _ in
            XCTFail("No transmission is allowed before usage is reserved")
            throw CancellationError()
        }
        do { _ = try await service.transcribe(audioURL: audio(in: root, seconds: 1), recordingID: UUID(), presetID: preset.id, language: "ko", apiKey: "demo"); XCTFail() }
        catch { XCTAssertEqual(try Data(contentsOf: ledgerFile), corruption) }
    }

    func testCompletedAudioIsRetainedWhenUsageReconciliationCannotWrite() async throws {
        let root = try library(), ledger = CloudUsageLedger(rootURL: root)
        let dir = root.appendingPathComponent("CloudUsage")
        let held = root.appendingPathComponent("HeldUsage")
        let service = CloudInferenceService(ledger: ledger, preferences: .init(), chunkSeconds: 1) { request in
            try FileManager.default.moveItem(at: dir, to: held)
            try Data("temporarily unavailable".utf8).write(to: dir)
            return self.response(request, self.turn)
        }
        let result = try await service.transcribe(audioURL: audio(in: root, seconds: 1), recordingID: UUID(),
                                                  presetID: "nova-3", language: "ko", apiKey: "demo")
        XCTAssertEqual(result.segments.first?.text, "hello")
        XCTAssertTrue(result.warnings.contains { $0.contains("사용 내역") })
        try FileManager.default.removeItem(at: dir)
        try FileManager.default.moveItem(at: held, to: dir)
        XCTAssertEqual(try ledger.snapshot().entries.first?.status, .reserved)
    }

    func testPreflightMatchesActualReservationForEachSummaryProvider() async throws {
        let ledger = CloudUsageLedger(rootURL: try library())
        let context = "과목 \"명칭\" /\n"
        for preset in CloudCatalog.presets(for: .summary) {
            let quoted = try CloudInferenceService.estimatedSummaryUSD(presetID: preset.id, segments: segments, context: context)
            let id = UUID()
            let service = CloudInferenceService(ledger: ledger, preferences: .init(), chunkSeconds: 1) { request in
                let reservation = try XCTUnwrap(ledger.snapshot().entries.first { $0.recordingID == id })
                XCTAssertEqual(reservation.estimatedUSD, quoted, accuracy: 0.0000000011)
                throw URLError(.notConnectedToInternet)
            }
            do { _ = try await service.summarize(recordingID: id, presetID: preset.id, segments: segments, context: context, apiKey: "demo"); XCTFail() }
            catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        }
    }

}
