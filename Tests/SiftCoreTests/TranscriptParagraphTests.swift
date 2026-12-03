import XCTest
import SiftCore

final class TranscriptParagraphTests: XCTestCase {
    func testKoreanFragmentsAndShortSentencesReadAsOneParagraph() throws {
        let input = [" 오늘은 ", "문장을", "이어 봅니다", ".", "다음 문장입니다!"]
            .enumerated().map { index, text in
                TranscriptSegment(start: Double(index * 2), end: Double(index * 2 + 2),
                                  speakerID: "speaker-1", text: text)
            }
        let paragraphs = TranscriptParagraph.group(input)
        XCTAssertEqual(paragraphs.count, 1)
        let paragraph = try XCTUnwrap(paragraphs.first)
        XCTAssertEqual(paragraph.text, "오늘은 문장을 이어 봅니다. 다음 문장입니다!")
        XCTAssertEqual(paragraph.segments, input)
        XCTAssertEqual(paragraph.memberIDs, input.map(\.id))
        XCTAssertEqual(paragraph.representative, input[0])
        XCTAssertEqual(paragraph.id, input[0].id)
        XCTAssertEqual(paragraph.start, 0)
        XCTAssertEqual(paragraph.end, 10)
        XCTAssertFalse(paragraph.isProvisional)
        XCTAssertTrue(TranscriptParagraph.group([]).isEmpty)
    }

    func testEnglishPunctuationAndParenthesesJoinAtFragmentEdges() {
        let input = ["Look", ",", "this is (", "very", ")", "clear", ".", "Is it?"]
            .enumerated().map { index, text in
                TranscriptSegment(start: Double(index), end: Double(index + 1), text: text)
            }
        XCTAssertEqual(TranscriptParagraph.group(input).map(\.text), ["Look, this is (very) clear. Is it?"])
    }

    func testClosingQuoteStaysWithItsSentenceAtAParagraphBreak() {
        let sentence = TranscriptSegment(start: 0, end: 24, text: "She said “let’s go.")
        let quote = TranscriptSegment(start: 24, end: 24.1, text: "”")
        let next = TranscriptSegment(start: 24.2, end: 26, text: "We went.")
        XCTAssertEqual(TranscriptParagraph.group([sentence, quote, next]).map(\.text),
                       ["She said “let’s go.”", "We went."])
    }

    func testSilenceAndSpeakerChangesCreateDistinctParagraphs() {
        let a = TranscriptSegment(start: 0, end: 2, speakerID: "mic:1", speakerName: "Kim", text: "First.")
        var b = a
        b.id = UUID()
        b.start = 6
        b.end = 8
        var c = TranscriptSegment(start: 8, end: 10, speakerID: "sys:1", speakerName: "Kim", text: "Second.")
        var renamed = TranscriptSegment(start: 10, end: 12, speakerID: "sys:1", speakerName: "Lee", text: "Third.")
        let unnamed = TranscriptSegment(start: 12, end: 14, text: "Fourth.")
        XCTAssertEqual(TranscriptParagraph.group([a, b, c, renamed, unnamed]).map(\.memberIDs),
                       [[a.id], [b.id], [c.id], [renamed.id], [unnamed.id]])
        c.speakerID = nil
        renamed.speakerID = nil
        XCTAssertEqual(TranscriptParagraph.group([c, renamed]).count, 2)
    }

    func testSelectedCorrectionKeepsParagraphAndEveryOriginalField() throws {
        let revision = UUID()
        let original = TranscriptSegment(start: 0, end: 2, speakerID: "s", text: "First", revisionID: revision)
        let base = TranscriptSegment(start: 2, end: 4, speakerID: "s", text: "Typo", revisionID: revision)
        let last = TranscriptSegment(start: 4, end: 6, speakerID: "s", text: "Last", revisionID: revision)
        var document = RecordingDocument(title: "Synthetic")
        document.applyFinalTranscript([original, base, last])
        try document.editSegment(id: base.id, text: "corrected")
        let visible = document.displaySegments
        let paragraphs = TranscriptParagraph.group(visible)
        XCTAssertEqual(paragraphs.map(\.text), ["First corrected Last"])
        XCTAssertEqual(paragraphs.flatMap(\.segments), visible)
        let correction = try XCTUnwrap(paragraphs.first?.segments.dropFirst().first)
        XCTAssertEqual(correction.parentSegmentID, base.id)
        XCTAssertNotEqual(correction.id, base.id)
        XCTAssertEqual(correction.origin, .edited)
        XCTAssertEqual(document.segments.first(where: { $0.id == base.id })?.text, "Typo")
        try document.editSegment(id: original.id, text: "Opening")
        let updated = TranscriptParagraph.group(document.displaySegments)
        XCTAssertEqual(updated.map(\.id), paragraphs.map(\.id))
        XCTAssertEqual(updated.first?.segments.first?.parentSegmentID, original.id)
    }

    func testCorrectionsCannotBridgeSourcesOrRevisions() {
        let live = TranscriptSegment(start: 0, end: 1, text: "Live", origin: .live)
        let edit = TranscriptSegment(start: 1, end: 2, text: "corrected", origin: .edited, parentSegmentID: UUID())
        let final = TranscriptSegment(start: 2, end: 3, text: "final")
        let otherRun = TranscriptSegment(start: 3, end: 4, text: "new run", revisionID: UUID())
        let unlinked = TranscriptSegment(start: 4, end: 5, text: "unlinked", origin: .edited, revisionID: otherRun.revisionID)
        XCTAssertEqual(TranscriptParagraph.group([live, edit, final, otherRun, unlinked]).map(\.memberIDs),
                       [[live.id, edit.id], [final.id], [otherRun.id], [unlinked.id]])
    }

    func testAppendingAndRevisingAnonymousLiveSpeechKeepsParagraphIdentity() throws {
        let first = TranscriptSegment(start: 0, end: 2, text: "We", origin: .live)
        var tail = TranscriptSegment(start: 2, end: 4, text: "start", isFinal: false, origin: .live)
        let before = try XCTUnwrap(TranscriptParagraph.group([first, tail]).first)
        XCTAssertTrue(before.isProvisional)
        XCTAssertEqual(before.text, "We start")
        tail.text = "started."
        tail.isFinal = true
        let next = TranscriptSegment(start: 4, end: 6, text: "Continue", isFinal: false, origin: .live)
        let updated = TranscriptParagraph.group([first, tail, next])
        XCTAssertEqual(updated.map(\.id), [before.id])
        XCTAssertEqual(updated.first?.text, "We started. Continue")
        XCTAssertEqual(updated.first?.memberIDs, [first.id, tail.id, next.id])
        XCTAssertEqual(updated.first?.isProvisional, true)
        XCTAssertEqual(TranscriptParagraph.group([first, tail]).first?.isProvisional, false)
    }

    func testLongSpeechBreaksAfterACompletedSentenceAndBoundsUnpunctuatedRuns() {
        let speech = (0..<50).map { (index: Int) -> TranscriptSegment in
            let start = Double(index) * 2
            return TranscriptSegment(start: start, end: start + 2, text: index == 13 ? "finished.”" : "next")
        }
        let paragraphs = TranscriptParagraph.group(speech)
        XCTAssertEqual(paragraphs.first?.memberIDs, speech.prefix(14).map(\.id))
        XCTAssertGreaterThan(paragraphs.count, 2)
        XCTAssertTrue(paragraphs.allSatisfy { $0.end - $0.start <= 50 })
        XCTAssertEqual(paragraphs.flatMap(\.segments), speech)

        let denseSpeech = (0..<30).map { _ in TranscriptSegment(start: 0, end: 2, text: String(repeating: "a", count: 50)) }
        let dense = TranscriptParagraph.group(denseSpeech)
        XCTAssertGreaterThan(dense.count, 1)
        XCTAssertTrue(dense.allSatisfy { $0.text.count <= 500 })
        XCTAssertEqual(dense.flatMap(\.segments), denseSpeech)
    }

    func testOverlappingTimingUsesFurthestMemberEndAndBlankMembersKeepTheirIDs() {
        let outer = TranscriptSegment(start: 0, end: 8, text: "One")
        let blank = TranscriptSegment(start: 1, end: 2, text: "  ")
        let next = TranscriptSegment(start: 7, end: 7.5, text: "two.")
        let grouped = TranscriptParagraph.group([outer, blank, next])
        XCTAssertEqual(grouped.map(\.text), ["One two."])
        XCTAssertEqual(grouped.first?.end, 8)
        XCTAssertEqual(grouped.first?.memberIDs, [outer.id, blank.id, next.id])
    }
}
