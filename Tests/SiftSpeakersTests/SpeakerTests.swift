import Foundation
import XCTest
import SiftCore
@testable import SiftSpeakers

final class SpeakerTests: XCTestCase {
    func testAttributesByTimeOnlyAndKeepsTranscriptAndEdits() {
        let original = TranscriptSegment(start: 1, end: 3, text: "오늘은", isFinal: false, origin: .live, revisionID: UUID())
        let edited = TranscriptSegment(start: 1, end: 3, text: "수정한 문장", origin: .edited, parentSegmentID: original.id)
        let named = TranscriptSegment(start: 1, end: 3, speakerID: "source-id", speakerName: "직접 지정", text: "기록")
        let returnTurn = TranscriptSegment(start: 8, end: 10, text: "다시")
        let second = TranscriptSegment(start: 5, end: 6, text: "응답")
        let segments = [returnTurn, second, original, edited, named]
        let turns = [SpeakerInterval(start: 8.1, end: 10, speaker: 1), .init(start: 4, end: 7, speaker: 2), .init(start: 0.9, end: 3.5, speaker: 1)]
        let labeled = SpeakerTimeline.attributing(segments, intervals: turns)
        XCTAssertEqual(labeled.map(\.speakerName), ["화자 1", "화자 2", "화자 1", nil, "직접 지정"])
        XCTAssertNotNil(labeled[2].speakerID)
        XCTAssertEqual(labeled[0].speakerID, labeled[2].speakerID)
        XCTAssertNotEqual(labeled[1].speakerID, labeled[2].speakerID)
        for index in segments.indices {
            var restored = labeled[index]
            restored.speakerID = segments[index].speakerID
            restored.speakerName = segments[index].speakerName
            XCTAssertEqual(restored, segments[index])
        }
    }

    func testLeavesOverlapChangingSpeakersMissingEvidenceAndInvalidTimesUnknown() {
        let turns = [SpeakerInterval(start: 0, end: 3, speaker: 1), .init(start: 2, end: 3, speaker: 2),
                     .init(start: 4, end: 4.5, speaker: 1), .init(start: 4, end: 4.5, speaker: 1),
                     .init(start: .nan, end: 10, speaker: 2), .init(start: 8, end: 9, speaker: 0)]
        let ranges: [(Double, Double)] = [(2, 3), (1, 3), (3, 4), (4, 5), (6, 6), (-1, 1), (8, 9)]
        let segments = ranges.map { TranscriptSegment(start: $0.0, end: $0.1, text: "기록") }
        XCTAssertEqual(SpeakerTimeline.attributing(segments, intervals: turns), segments)
    }

    func testMissingModelFailsWithoutLaunchingHelper() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = LocalSpeakerService(modelDirectory: directory, helperURL: URL(fileURLWithPath: "/bin/false"))
        XCTAssertFalse(service.isInstalled)
        do {
            _ = try await service.diarize(audioURL: directory.appendingPathComponent("missing.wav"))
            XCTFail("Expected local model error")
        } catch { XCTAssertEqual(error as? LocalSpeakerError, LocalSpeakerService.isSupported ? .modelMissing : .unsupported) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }
}
