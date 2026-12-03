import XCTest
import SiftCore
@testable import SiftApp

final class ReaderPresentationTests: XCTestCase {
    func testLocalSpeakerLabelsAreNeutralAndLocalize() {
        let speaker = TranscriptSegment(start: 0, end: 2, speakerID: "local-fixture-2", speakerName: "화자 2", text: "A synthetic sentence.")
        let labels = TranscriptSpeakerLabels(segments: [speaker])
        XCTAssertEqual(labels.name(for: speaker, language: .ko), "화자 1")
        XCTAssertEqual(labels.name(for: speaker, language: .en), "Speaker 1")
    }

    func testManualSpeakerNameSurvivesPresentationAndLanguageSwitch() {
        let speaker = TranscriptSegment(start: 0, end: 2, speakerID: "local-1", speakerName: "  선생님  ", text: "Synthetic speech.")
        let labels = TranscriptSpeakerLabels(segments: [speaker])
        XCTAssertEqual(labels.name(for: speaker, language: .ko), "선생님")
        XCTAssertEqual(labels.name(for: speaker, language: .en), "선생님")
    }

    func testClearedLocalSpeakerNameFallsBackToNeutralNumber() {
        let speaker = TranscriptSegment(start: 0, end: 2, speakerID: "local-2", text: "Synthetic speech.")
        XCTAssertEqual(TranscriptSpeakerLabels(segments: [speaker]).name(for: speaker, language: .ko), "화자 1")
    }
}

extension ReaderPresentationTests {
    func testTextClickMapsUnicodeAndRepeatedFragmentsToTheirOwnTime() {
        let paragraphs = TranscriptParagraph.group([
            .init(start: 1, end: 3, text: "안녕 👋 반복"),
            .init(start: 3, end: 5, text: "반복 English.")
        ])
        let paragraph = paragraphs[0]
        let navigation = TranscriptTextNavigation(paragraph: paragraph)
        let text = paragraph.text as NSString
        let last = text.range(of: "반복", options: .backwards).location
        XCTAssertEqual(navigation.target(at: last, selectedLength: 0, clickCount: 1, dragged: false, modified: false), 3)
        XCTAssertEqual(navigation.target(at: 0, selectedLength: 0, clickCount: 1, dragged: false, modified: false), 1)
    }

    func testSelectionAndWordSelectionDoNotSeek() {
        let paragraph = TranscriptParagraph.group([.init(start: 8, end: 10, text: "Select these words")])[0]
        let navigation = TranscriptTextNavigation(paragraph: paragraph)
        XCTAssertNil(navigation.target(at: 1, selectedLength: 6, clickCount: 1, dragged: true, modified: false))
        XCTAssertNil(navigation.target(at: 1, selectedLength: 0, clickCount: 1, dragged: true, modified: false))
        XCTAssertNil(navigation.target(at: 1, selectedLength: 0, clickCount: 2, dragged: false, modified: false))
        XCTAssertNil(navigation.target(at: 1, selectedLength: 0, clickCount: 1, dragged: false, modified: true))
    }
}

extension ReaderPresentationTests {
    func testProviderSpeakerTokensBecomeStableNeutralNumbersWithoutMutatingNames() {
        let first = TranscriptSegment(start: 0, end: 1, speakerID: "part-1:0", speakerName: "구간 1 · 화자 0", text: "One")
        let second = TranscriptSegment(start: 1, end: 2, speakerID: "part-1:A", speakerName: "구간 1 · 화자 A", text: "Two")
        var renamed = second
        renamed.speakerName = "Mina"
        let labels = TranscriptSpeakerLabels(segments: [first, second, first])
        XCTAssertEqual(labels.name(for: first, language: .ko), "화자 1")
        XCTAssertEqual(labels.name(for: second, language: .en), "Speaker 2")
        XCTAssertEqual(labels.name(for: renamed, language: .ko), "Mina")
        XCTAssertEqual(first.speakerName, "구간 1 · 화자 0")
        var reset = second
        reset.speakerName = nil
        XCTAssertEqual(labels.name(for: reset, language: .ko), "화자 2")
    }
}
