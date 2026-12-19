import Foundation
import SiftCore
import XCTest
@testable import SiftTranscription

final class CloudSummaryRequestTests: XCTestCase {
    private let segments = [TranscriptSegment(start: 0, end: 1, text: "회의는 금요일입니다.")]

    private func service(transport: @escaping TranscriptionService.Transport) throws -> CloudInferenceService {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return CloudInferenceService(ledger: CloudUsageLedger(rootURL: root), preferences: .init(),
                                     chunkSeconds: 1, transport: transport)
    }

    private func reply(_ request: URLRequest, status: Int, body: String) -> (Data, HTTPURLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func testAllSummaryStylesUseSelectedProviderSchemaAndLengthGuidance() async throws {
        for id in ["gpt-6-luna", "gpt-6.2-sol", "claude-sonnet-5-5"] {
            for style in [SummaryStyle.standard, .concise, .detailed] {
                try await checkSummaryRequest(id: id, style: style)
            }
        }
    }

    private func checkSummaryRequest(id: String, style: SummaryStyle) async throws {
        let service = try service { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["model"] as? String, id)
            let instructionsKey = id == "claude-sonnet-5-5" ? "system" : "instructions"
            let instructions = try XCTUnwrap(body[instructionsKey] as? String)
            XCTAssertTrue(instructions.contains(style.selectionInstructions))
            let format: [String: Any]
            let success: String
            if id == "claude-sonnet-5-5" {
                format = try XCTUnwrap((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
                XCTAssertNil(format["strict"])
                XCTAssertNil(format["name"])
                success = #"{"type":"message","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"{\"title\":\"일정\",\"summary\":\"금요일 회의\"}"}]}"#
            } else {
                format = try XCTUnwrap((body["text"] as? [String: Any])?["format"] as? [String: Any])
                let input = try XCTUnwrap(body["input"] as? String)
                if format["type"] as? String == "json_object" && !input.localizedCaseInsensitiveContains("json") {
                    return self.reply(request, status: 400, body: #"{"error":{"param":"input","type":"invalid_request_error"}}"#)
                }
                XCTAssertEqual(format["strict"] as? Bool, true)
                XCTAssertNotNil(format["name"] as? String)
                success = #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"title\":\"일정\",\"summary\":\"금요일 회의\"}"}]}]}"#
            }
            XCTAssertEqual(format["type"] as? String, "json_schema")
            let schema = try XCTUnwrap(format["schema"] as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            XCTAssertEqual(Set(try XCTUnwrap(schema["required"] as? [String])), ["title", "summary"])
            XCTAssertEqual(schema["properties"] as? [String: [String: String]],
                           ["title": ["type": "string"], "summary": ["type": "string"]])
            return self.reply(request, status: 200, body: success)
        }
        let result = try await service.summarize(recordingID: UUID(), presetID: id, segments: segments, apiKey: "fixture-key", style: style)
        XCTAssertEqual(result.generatedTitle, "일정")
        XCTAssertEqual(result.summary, "금요일 회의")
    }

    func testProvidersRequestStudyNotesAndKeepSourceMaterialInUserInput() throws {
        for provider in [CloudProvider.openAI, .anthropic] {
            let payload = try TranscriptionService.summaryPayload(segments: segments, context: "Fixture terminology",
                                                                  provider: provider, modelID: "fixture", structured: true)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            let instructions = try XCTUnwrap(body[provider == .openAI ? "instructions" : "system"] as? String)
            XCTAssertTrue(instructions.contains("lecture"))
            XCTAssertTrue(instructions.contains("example"))
            XCTAssertFalse(instructions.contains("Fixture terminology"))
            XCTAssertFalse(instructions.contains(segments[0].text))
        }
    }

    func testBadRequestShowsOnlyFixedGuidanceForProviderEvidence() async throws {
        let cases = [
            ("gpt-6-luna", #"{"code":"context_length_exceeded","param":"input"}"#, "입력 길이"),
            ("gpt-6-luna", #"{"code":"invalid_json_schema","message":"fixture-private"}"#, "출력 형식"),
            ("gpt-6.2-sol", #"{"code":"unsupported_value","param":"text.format.type","message":"fixture-private"}"#, "출력 형식"),
            ("gpt-6.2-sol", #"{"param":"model","message":"fixture-private"}"#, "모델 목록"),
            ("claude-sonnet-5-5", #"{"type":"invalid_request_error","message":"prompt is too long: fixture-private"}"#, "입력 길이"),
            ("claude-sonnet-5-5", #"{"type":"invalid_request_error","message":"fixture-private","code":"fixture-private","param":"fixture-private"}"#, "지원 문의")
        ]
        for (id, detail, hint) in cases {
            let service = try service { request in
                self.reply(request, status: 400, body: #"{"error":\#(detail),"request_id":"fixture-private"}"#)
            }
            do {
                _ = try await service.summarize(recordingID: UUID(), presetID: id, segments: segments, apiKey: "fixture-key")
                XCTFail("A rejected request produced a summary")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("HTTP 400"))
                XCTAssertTrue(error.localizedDescription.contains(hint), error.localizedDescription)
                XCTAssertFalse(error.localizedDescription.contains("fixture"))
            }
        }
    }
}
