import Foundation
import SiftCore
import XCTest
@testable import SiftTranscription

final class SummarySpeakerLabelTests: XCTestCase {
    func testSummaryUsesDisplayOrderAndManualNames() throws {
        let segments = [
            TranscriptSegment(start: 0, end: 1, speakerID: "part-1:0", speakerName: "구간 1 · 화자 0", text: "One"),
            TranscriptSegment(start: 1, end: 2, speakerID: "part-1:A", speakerName: "Part 1 · Speaker A", text: "Two"),
            TranscriptSegment(start: 2, end: 3, speakerID: "part-2:0", speakerName: "Mina", text: "Three")
        ]
        for language in [InterfaceLanguage.en, .ko] {
            let body = try TranscriptionService.summaryPayload(segments: segments, context: "", provider: .openAI,
                                                               modelID: "fixture", structured: true, speakerLanguage: language)
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let input = try XCTUnwrap(request["input"] as? String)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
            let rows = try XCTUnwrap(json["transcript"] as? [[String: Any]])
            XCTAssertEqual(rows.compactMap { $0["speaker"] as? String },
                           [language.text("화자 1", "Speaker 1"), language.text("화자 2", "Speaker 2"), "Mina"])
        }
    }
}
