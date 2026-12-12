import Foundation
import XCTest
import SiftCore
@testable import SiftApp

@MainActor
final class InterfaceDiagnosticsTests: XCTestCase {
    func testCallLimitAndPartialDiagnosticsSwitchWithoutMutatingSavedSpeech() {
        let message = CloudUsageError.callLimitReached.localizedDescription
        let english = LocalWorkspaceController.displayMessage(message, language: .en)
        XCTAssertTrue(english.contains("call limit"))
        XCTAssertFalse(english.contains("예산"))
        XCTAssertEqual(LocalWorkspaceController.displayMessage(english, language: .ko), message)
        let partial = "부분 전사입니다. 구간 2부터 완료하지 못했습니다. " + message
        let translated = LocalWorkspaceController.displayMessage(partial, language: .en)
        XCTAssertTrue(translated.contains("part 2"))
        XCTAssertTrue(translated.contains("call limit"))
        let speech = "회의에서 budget 이라는 말을 사용했습니다."
        XCTAssertEqual(LocalWorkspaceController.displayMessage(speech, language: .en), speech)
        let speaker = TranscriptSegment(start: 0, end: 1, speakerID: "part-2:0", speakerName: "구간 2 · 화자 0", text: speech)
        let labels = TranscriptSpeakerLabels(segments: [speaker])
        XCTAssertEqual(labels.name(for: speaker, language: .en), "Speaker 1")
        var renamed = speaker
        renamed.speakerName = "내가 붙인 이름"
        XCTAssertEqual(labels.name(for: renamed, language: .en), "내가 붙인 이름")
        XCTAssertEqual(speaker.text, speech)
    }
}
