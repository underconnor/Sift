import XCTest
import SiftCore

final class TranscriptEditPresentationTests: XCTestCase {
    func testLiveCorrectionJoinsTheAttributedParagraphOfEachSelectedFinal() throws {
        let live = TranscriptSegment(start: 2, end: 4, text: "draft", origin: .live)
        var document = RecordingDocument(title: "Fixture", segments: [live])
        try document.editSegment(id: live.id, text: "corrected")
        let storedEdit = try XCTUnwrap(document.segments.last)

        // Attribution annotates originals and leaves stored corrections alone.
        func selectNewFinal(speaker: String, name: String) {
            let final = ["First", "middle", "last."].enumerated().map { index, text in
                TranscriptSegment(start: Double(index * 2), end: Double(index * 2 + 2),
                                  speakerID: speaker, speakerName: name, text: text)
            }
            document.applyFinalTranscript(final)
        }
        selectNewFinal(speaker: "local-a-1", name: "화자 1")
        let firstRevision = try XCTUnwrap(document.activeFinalRevisionID)
        selectNewFinal(speaker: "part-1:B", name: "Morgan")
        let secondRevision = try XCTUnwrap(document.activeFinalRevisionID)
        let recordedHistory = document.segments

        for (revision, speaker, name) in [(secondRevision, "part-1:B", "Morgan"),
                                           (firstRevision, "local-a-1", "화자 1")] {
            if document.activeFinalRevisionID != revision { XCTAssertTrue(document.selectFinalRevision(revision)) }
            let visible = document.displaySegments
            let correction = try XCTUnwrap(visible.first { $0.id == storedEdit.id })
            XCTAssertEqual(correction.revisionID, revision)
            XCTAssertEqual(correction.speakerID, speaker)
            XCTAssertEqual(correction.speakerName, name)
            XCTAssertEqual(correction.parentSegmentID, live.id)
            XCTAssertEqual(correction.origin, .edited)
            XCTAssertEqual(TranscriptParagraph.group(visible).map(\.text), ["First corrected last."])
            XCTAssertTrue(document.unmatchedEdits.isEmpty)
        }
        XCTAssertTrue(document.selectLiveCaptions())
        XCTAssertEqual(document.displaySegments, [storedEdit])
        XCTAssertEqual(document.segments, recordedHistory)
    }

    func testDirectCorrectionTracksRetimedOriginalAndItsCurrentManualSpeakerName() throws {
        let live = TranscriptSegment(start: 1, end: 2, speakerID: "speaker", speakerName: "Alex",
                                     text: "draft", isFinal: false, origin: .live)
        var document = RecordingDocument(title: "Fixture", segments: [live])
        try document.editSegment(id: live.id, text: "corrected")
        let storedEdit = try XCTUnwrap(document.segments.last)
        document.segments[0].start = 1.25
        document.segments[0].end = 2.5
        document.segments[0].speakerName = "Alex Kim"

        let correction = try XCTUnwrap(document.displaySegments.first)
        XCTAssertEqual(correction.id, storedEdit.id)
        XCTAssertEqual(correction.parentSegmentID, live.id)
        XCTAssertEqual(correction.start, 1.25)
        XCTAssertEqual(correction.end, 2.5)
        XCTAssertEqual(correction.speakerID, "speaker")
        XCTAssertEqual(correction.speakerName, "Alex Kim")
        XCTAssertEqual(correction.text, "corrected")
        XCTAssertTrue(correction.isFinal)
        XCTAssertEqual(document.segments.last, storedEdit)
    }

    func testEditOnlySpeakerNameStaysWithItsOwnLineage() throws {
        let live = TranscriptSegment(start: 0, end: 2, text: "draft", origin: .live)
        var document = RecordingDocument(title: "Fixture", segments: [live])
        try document.editSegment(id: live.id, text: "corrected")
        document.segments[1].speakerName = "Sam"
        XCTAssertEqual(document.displaySegments.first?.speakerName, "Sam")

        document.applyFinalTranscript([TranscriptSegment(start: 0, end: 2, text: "final")])
        XCTAssertNil(try XCTUnwrap(document.displaySegments.first).speakerName)
        XCTAssertEqual(document.segments[1].speakerName, "Sam")
    }

    func testOverlappingSlotsAndConflictingSpeakerLeaveTheCorrectionInHistory() throws {
        let live = TranscriptSegment(start: 0, end: 2, speakerID: "source-a", text: "draft", origin: .live)
        var document = RecordingDocument(title: "Fixture", segments: [live])
        try document.editSegment(id: live.id, text: "corrected")
        let storedEdit = try XCTUnwrap(document.segments.last)
        let first = TranscriptSegment(start: 0, end: 2, text: "first")
        let second = TranscriptSegment(start: 0, end: 2, text: "second")
        document.applyFinalTranscript([first, second])
        XCTAssertEqual(Set(document.displaySegments.map(\.id)), [first.id, second.id])
        XCTAssertEqual(document.unmatchedEdits, [storedEdit])

        let conflicting = TranscriptSegment(start: 0, end: 2, speakerID: "source-b", text: "another voice")
        document.applyFinalTranscript([conflicting])
        XCTAssertEqual(document.displaySegments.map(\.id), [conflicting.id])
        XCTAssertEqual(document.unmatchedEdits, [storedEdit])
    }
}
