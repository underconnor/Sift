import AppKit
import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class TranscriptTextInteractionTests: XCTestCase {
    private func mouse(_ type: NSEvent.EventType = .leftMouseDown, count: Int = 1, x: CGFloat = 12,
                       flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 10), modifierFlags: flags,
            timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, clickCount: count, pressure: 1))
    }

    func testUnboundedProposalsCannotChangeTheDisplayedTextLayout() throws {
        let view = PassageTextView()
        let container = try XCTUnwrap(view.textContainer)
        view.textContainerInset = .zero
        container.widthTracksTextView = false
        view.setFrameSize(NSSize(width: 280, height: 60))
        for width: CGFloat? in [nil, 0, -1, .nan, .infinity] {
            XCTAssertNil(view.measuredSize(for: width))
            XCTAssertEqual(container.containerSize.width, 280)
        }
    }

    func testTrialMeasurementPreservesFrameWrappingAndResizeUpdatesGlyphLocations() throws {
        let view = PassageTextView()
        view.textContainerInset = .zero
        let container = try XCTUnwrap(view.textContainer)
        let layout = try XCTUnwrap(view.layoutManager)
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        view.font = .systemFont(ofSize: 15)
        view.string = Array(repeating: "a selectable passage", count: 6).joined(separator: " ")
        func lastGlyphY() -> CGFloat {
            layout.ensureLayout(for: container)
            let last = NSRange(location: layout.numberOfGlyphs - 1, length: 1)
            return layout.boundingRect(forGlyphRange: last, in: container).minY
        }
        view.setFrameSize(NSSize(width: 300, height: 160))
        let wideY = lastGlyphY()
        let wideSize = try XCTUnwrap(view.measuredSize(for: 300))
        let narrowSize = try XCTUnwrap(view.measuredSize(for: 95))
        XCTAssertGreaterThan(narrowSize.height, wideSize.height)
        XCTAssertEqual(container.containerSize.width, 300)
        XCTAssertEqual(lastGlyphY(), wideY)
        view.setFrameSize(NSSize(width: 95, height: 160))
        XCTAssertEqual(container.containerSize.width, 95)
        XCTAssertGreaterThan(lastGlyphY(), wideY)
    }

    func testSingleClickWaitsAndEmitsOnceWhileDoubleAndTripleCancelTheFirstDeadline() throws {
        var jobs: [DispatchWorkItem] = []
        let input = TranscriptClickInteraction(schedule: { jobs.append($0) })
        var fired: [Double] = []
        input.begin(try mouse())
        input.finish(target: 3) { fired.append($0) }
        XCTAssertTrue(fired.isEmpty)
        XCTAssertEqual(jobs.count, 1)
        jobs[0].perform()
        XCTAssertEqual(fired, [3])
        input.begin(try mouse())
        input.finish(target: 9) { fired.append($0) }
        input.begin(try mouse(count: 2))
        input.finish(target: 9) { fired.append($0) }
        input.begin(try mouse(count: 3))
        input.finish(target: 9) { fired.append($0) }
        jobs.dropFirst().forEach { $0.perform() }
        XCTAssertEqual(fired, [3])
    }

    func testDragReturningToItsStartAndModifiedClicksNeverSchedulePlayback() throws {
        var jobs: [DispatchWorkItem] = []
        let input = TranscriptClickInteraction(schedule: { jobs.append($0) })
        input.begin(try mouse())
        input.sample(try mouse(.leftMouseDragged, x: 48))
        input.sample(try mouse(.leftMouseUp))
        input.finish(target: 3) { _ in XCTFail("Drag sought playback") }
        for flags: NSEvent.ModifierFlags in [.shift, .command, .option, .control] {
            input.begin(try mouse(flags: flags))
            input.finish(target: 4) { _ in XCTFail("Modified click sought playback") }
        }
        XCTAssertTrue(jobs.isEmpty)
    }

    func testNativeSelectionGoingNonemptyThenCollapsingAndLateSelectionCancelSeek() throws {
        var jobs: [DispatchWorkItem] = []
        let view = PassageTextView()
        view.string = "Selectable words"
        view.clickInteraction = TranscriptClickInteraction(schedule: { jobs.append($0) })
        var fired = false
        view.clickInteraction.begin(try mouse())
        view.setSelectedRanges([NSValue(range: NSRange(location: 0, length: 5))], affinity: .downstream, stillSelecting: true)
        view.setSelectedRanges([NSValue(range: NSRange(location: 0, length: 0))], affinity: .downstream, stillSelecting: false)
        view.clickInteraction.finish(target: 1) { _ in fired = true }
        XCTAssertTrue(jobs.isEmpty)
        view.clickInteraction.begin(try mouse())
        view.clickInteraction.finish(target: 2) { _ in fired = true }
        view.setSelectedRanges([NSValue(range: NSRange(location: 1, length: 2))], affinity: .downstream, stillSelecting: false)
        jobs.forEach { $0.perform() }
        XCTAssertFalse(fired)
    }

    func testReusedOrRemovedParagraphCannotSeekUsingAnOldTarget() throws {
        var jobs: [DispatchWorkItem] = []
        let view = PassageTextView()
        view.clickInteraction = TranscriptClickInteraction(schedule: { jobs.append($0) })
        var fired = false
        let first = try XCTUnwrap(TranscriptParagraph.group([.init(start: 0, end: 1, text: "A")]).first)
        let next = try XCTUnwrap(TranscriptParagraph.group([.init(start: 4, end: 5, text: "A")]).first)
        view.navigation = TranscriptTextNavigation(paragraph: first)
        view.clickInteraction.begin(try mouse())
        view.clickInteraction.finish(target: 0) { _ in fired = true }
        view.navigation = TranscriptTextNavigation(paragraph: next)
        jobs[0].perform()
        view.clickInteraction.begin(try mouse())
        view.clickInteraction.finish(target: 4) { _ in fired = true }
        TranscriptInteractiveText.dismantleNSView(view, coordinator: ())
        jobs[1].perform()
        XCTAssertFalse(fired)
    }
}
