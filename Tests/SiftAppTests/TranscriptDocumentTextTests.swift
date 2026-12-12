import AppKit
import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class TranscriptDocumentTextTests: XCTestCase {
    private let segments = [
        TranscriptSegment(start: 0, end: 1, speakerID: "a", text: "처음 🐈"),
        TranscriptSegment(start: 7, end: 8, speakerID: "a", text: "둘째 👩🏽‍🔬"),
        TranscriptSegment(start: 8, end: 9, speakerID: "a", text: "정정", origin: .edited, parentSegmentID: UUID()),
        TranscriptSegment(start: 17, end: 18, speakerID: "b", text: "마지막 문장")
    ]

    private func makeView(headers: Bool = false) -> (TranscriptDocumentTextView, TranscriptDocumentContent) {
        let paragraphs = TranscriptParagraph.group(segments)
        let names: [UUID: String] = headers ? Dictionary(uniqueKeysWithValues: paragraphs.map {
            ($0.id, $0.representative.speakerID == "a" ? "민아" : "태현")
        }) : [:]
        let content = TranscriptDocumentContent(paragraphs: paragraphs, speakerNames: names,
                                                query: "", showsTimeline: headers, language: .en)
        let view = TranscriptDocumentTextView()
        view.configureForTranscript()
        view.display(content, playingSegmentID: nil)
        return (view, content)
    }

    func testNativeCopyAcrossThreeParagraphsUsesExactUTF16SelectionAndCancelsSeek() throws {
        let (view, _) = makeView()
        let string = view.string as NSString
        let start = string.range(of: "🐈").location
        let end = NSMaxRange(string.range(of: "마지막"))
        var jobs: [DispatchWorkItem] = []
        view.clickInteraction = TranscriptClickInteraction(schedule: { jobs.append($0) })
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        view.clickInteraction.begin(event)
        view.setSelectedRange(NSRange(location: start, length: end - start))
        view.clickInteraction.finish(target: 7) { _ in XCTFail("Copy selection sought playback") }
        XCTAssertTrue(jobs.isEmpty)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertEqual(view.selectedRange(), NSRange(location: start, length: end - start))
        XCTAssertTrue(view.writeSelection(to: pasteboard, types: view.writablePasteboardTypes))
        XCTAssertEqual(pasteboard.string(forType: .string), "🐈\n\n둘째 👩🏽‍🔬 정정\n\n마지막")
    }

    func testOnlyTimestampAndSpokenTextSeekAndMenuActionsStillTargetTheirPassage() throws {
        let application = NSApplication.shared
        let (view, content) = makeView(headers: true)
        let string = view.string as NSString
        XCTAssertEqual(view.string.components(separatedBy: "민아").count - 1, 1)
        let firstHeader = string.range(of: "민아").location
        let secondHeader = string.range(of: "00:07").location
        let edited = string.range(of: "정정").location
        XCTAssertNil(view.seekTime(at: firstHeader))
        for offset in 0..<5 {
            XCTAssertEqual(view.seekTime(at: secondHeader + offset), 7)
        }
        XCTAssertNil(view.seekTime(at: NSMaxRange(string.range(of: "00:07"))))
        XCTAssertNil(view.seekTime(at: string.range(of: "  ·  ").location))
        XCTAssertNil(view.seekTime(at: string.range(of: "Edited").location))
        XCTAssertEqual(view.seekTime(at: string.range(of: "👩🏽‍🔬").location + 1), 7)
        XCTAssertEqual(view.seekTime(at: edited), 8)
        var editedID: UUID?, renamedID: UUID?, inspectedID: UUID?, focusedID: UUID?
        var playedFrom: Double?
        view.play = { playedFrom = $0.start }
        view.edit = { editedID = $0.id }
        view.rename = { renamedID = $0.id }
        view.inspect = { inspectedID = $0.id }
        view.focusParagraph = { focusedID = $0 }
        view.setSelectedRange(NSRange(location: edited, length: 0))
        XCTAssertEqual(focusedID, content.paragraphs[1].id)
        func choose(_ title: String, at location: Int) throws {
            let menu = NSMenu()
            view.addDocumentActions(to: menu, at: location)
            menu.update()
            let item = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertTrue(item.isEnabled, title)
            XCTAssertTrue(application.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        try choose("Edit transcript passages…", at: edited)
        try choose("Rename speaker…", at: secondHeader)
        try choose("View original passage", at: edited)
        try choose("Play from here", at: edited)
        XCTAssertEqual(playedFrom, 8)
        XCTAssertEqual(editedID, content.paragraphs[1].id)
        XCTAssertEqual(renamedID, content.paragraphs[1].id)
        XCTAssertEqual(inspectedID, segments[2].id)
    }

    func testTimelineRenameAndPassageEditPreserveSelectionAndFocusedParagraph() {
        let (view, content) = makeView()
        var focused: [UUID] = []
        view.focusParagraph = { focused.append($0) }
        let needle = "👩🏽‍🔬 정정"
        let previous = (view.string as NSString).range(of: needle)
        view.setSelectedRange(previous)
        let names = Dictionary(uniqueKeysWithValues: content.paragraphs.map { ($0.id, "새 이름") })
        let withHeaders = TranscriptDocumentContent(paragraphs: content.paragraphs, speakerNames: names,
                                                    query: "", showsTimeline: true, language: .en)
        view.display(withHeaders, playingSegmentID: nil)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), needle)
        XCTAssertEqual(focused, [content.paragraphs[1].id])
        let range = (view.string as NSString).range(of: "정정")
        view.setSelectedRange(range)
        var revised = segments
        revised[1].text = "다시 편집한 긴 한국어 구간"
        let edited = TranscriptDocumentContent(paragraphs: TranscriptParagraph.group(revised), speakerNames: names,
                                               query: "", showsTimeline: true, language: .en)
        view.display(edited, playingSegmentID: nil)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "정정")
        XCTAssertEqual(focused, [content.paragraphs[1].id])
    }

    func testNativeCopyKeepsSpeakerAndTimeWhileDroppingOnlyBadgeAttributes() {
        let (view, _) = makeView(headers: true)
        view.selectAll(nil)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(view.writeSelection(to: board, types: view.writablePasteboardTypes))
        let copied = board.string(forType: .string) ?? ""
        XCTAssertTrue(copied.contains("민아  ·  00:00"))
        XCTAssertTrue(copied.contains("00:07\n둘째"))
        XCTAssertFalse(copied.contains("Edited"))
        XCTAssertTrue(view.string.contains("Edited"))
    }

    func testRegroupingReportsTheParagraphContainingThePreservedSelection() async {
        var rows = [
            TranscriptSegment(start: 0, end: 24, speakerID: "a", text: "First ends."),
            TranscriptSegment(start: 24, end: 25, speakerID: "a", text: "Second passage")
        ]
        func content() -> TranscriptDocumentContent {
            .init(paragraphs: TranscriptParagraph.group(rows), speakerNames: [:], query: "", showsTimeline: false, language: .en)
        }
        let view = TranscriptDocumentTextView()
        view.configureForTranscript()
        var focused: UUID?
        view.focusParagraph = { focused = $0 }
        view.display(content(), playingSegmentID: nil)
        view.setSelectedRange((view.string as NSString).range(of: "Second"))
        XCTAssertEqual(focused, rows[1].id)
        rows[0].text = "First continues"
        XCTAssertEqual(content().paragraphs.count, 1)
        view.display(content(), playingSegmentID: nil)
        let merged = expectation(description: "Merged paragraph focus")
        DispatchQueue.main.async { merged.fulfill() }
        await fulfillment(of: [merged], timeout: 1)
        XCTAssertEqual(focused, rows[0].id)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "Second")
        rows[0].text = "First ends."
        view.display(content(), playingSegmentID: nil)
        let split = expectation(description: "Split paragraph focus")
        DispatchQueue.main.async { split.fulfill() }
        await fulfillment(of: [split], timeout: 1)
        XCTAssertEqual(focused, rows[1].id)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "Second")
    }

    func testTrailingLineSpaceOffersParagraphActionsWithoutClickToSeek() throws {
        let app = NSApplication.shared
        let (view, content) = makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 260),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = view
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        layout.ensureLayout(for: container)
        var editedID: UUID?
        view.edit = { editedID = $0.id }
        for (index, word) in [(1, "둘째"), (2, "마지막")] {
            let char = (view.string as NSString).range(of: word).location
            let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: char), effectiveRange: nil)
            let point = view.convert(NSPoint(x: 480, y: view.textContainerOrigin.y + line.midY), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
            XCTAssertNil(view.glyphCharacterIndex(for: event).flatMap(view.seekTime(at:)))
            let menu = try XCTUnwrap(view.menu(for: event))
            let item = try XCTUnwrap(menu.item(withTitle: "Edit transcript passages…"))
            XCTAssertTrue(app.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(editedID, content.paragraphs[index].id)
        }
    }

    func testPlaybackOnlyUpdateKeepsLayoutAndNativeSelection() throws {
        let (view, content) = makeView()
        let old = try XCTUnwrap(view.documentLayout)
        let range = (view.string as NSString).range(of: "둘째 👩🏽‍🔬")
        view.setSelectedRange(range)
        view.display(content, playingSegmentID: segments[1].id)
        XCTAssertIdentical(view.documentLayout, old)
        XCTAssertEqual(view.selectedRange(), range)
        let layout = try XCTUnwrap(view.layoutManager)
        XCTAssertNotNil(layout.temporaryAttribute(.underlineStyle, atCharacterIndex: range.location, effectiveRange: nil))
        view.display(content, playingSegmentID: nil)
        XCTAssertNil(layout.temporaryAttribute(.underlineStyle, atCharacterIndex: range.location, effectiveRange: nil))
    }
}
