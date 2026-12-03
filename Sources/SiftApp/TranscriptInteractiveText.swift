import AppKit
import SwiftUI
import SiftCore

/// Use native text selection; only a completed, unmodified single click seeks.
struct TranscriptInteractiveText: NSViewRepresentable {
    @Environment(\.interfaceLanguage) private var language
    let paragraph: TranscriptParagraph
    let query: String
    let canSeek: Bool
    let seek: (Double) -> Void

    func makeNSView(context: Context) -> PassageTextView {
        let view = PassageTextView()
        view.configureForTranscript()
        return view
    }

    func updateNSView(_ view: PassageTextView, context: Context) {
        view.navigation = TranscriptTextNavigation(paragraph: paragraph)
        view.seek = canSeek ? seek : nil
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        let text = NSMutableAttributedString(string: paragraph.text, attributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: style
        ])
        if !query.isEmpty {
            let string = paragraph.text as NSString
            var remaining = NSRange(location: 0, length: string.length)
            while remaining.length > 0 {
                let found = string.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: remaining)
                guard found.location != NSNotFound, found.length > 0 else { break }
                text.addAttributes([.backgroundColor: NSColor.findHighlightColor, .foregroundColor: NSColor.black], range: found)
                remaining = NSRange(location: NSMaxRange(found), length: string.length - NSMaxRange(found))
            }
        }
        if view.textStorage?.isEqual(to: text) != true {
            let selection = view.selectedRange()
            view.textStorage?.setAttributedString(text)
            let location = min(selection.location, text.length)
            view.setSelectedRange(NSRange(location: location, length: min(selection.length, text.length - location)))
            view.invalidateIntrinsicContentSize()
        }
        view.setAccessibilityLabel(paragraph.text)
        view.setAccessibilityHelp(canSeek ? language.text("클릭하면 재생 위치를 이동합니다. 드래그하면 글자를 선택합니다.", "Click to move playback here. Drag to select text.") : "")
    }

    static func dismantleNSView(_ view: PassageTextView, coordinator: ()) {
        view.clickInteraction.cancel()
        view.seek = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PassageTextView, context: Context) -> CGSize? {
        nsView.measuredSize(for: proposal.width)
    }
}

struct TranscriptTextNavigation: Equatable {
    private struct Target: Equatable {
        let range: NSRange
        let time: Double
    }
    private let paragraphID: UUID
    private let content: String
    private let targets: [Target]

    init(paragraph: TranscriptParagraph) {
        paragraphID = paragraph.id
        content = paragraph.text
        let text = paragraph.text as NSString
        var offset = 0
        targets = paragraph.segments.compactMap { segment in
            let fragment = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fragment.isEmpty, offset <= text.length else { return nil }
            let range = text.range(of: fragment, range: NSRange(location: offset, length: text.length - offset))
            guard range.location != NSNotFound else { return nil }
            offset = NSMaxRange(range)
            return Target(range: range, time: segment.start)
        }
    }

    func target(at index: Int, selectedLength: Int, clickCount: Int, dragged: Bool, modified: Bool) -> Double? {
        guard selectedLength == 0, clickCount == 1, !dragged, !modified else { return nil }
        return targets.first { NSLocationInRange(index, $0.range) }?.time
    }
}

/// AppKit delivers the first mouse-up before deciding whether the next down is a double click.
@MainActor
final class TranscriptClickInteraction {
    private let schedule: (DispatchWorkItem) -> Void
    private var origin: NSPoint?
    private var pending: DispatchWorkItem?
    private var token: UUID?
    private let modifiers: NSEvent.ModifierFlags = [.shift, .command, .option, .control]

    init(schedule: @escaping (DispatchWorkItem) -> Void = { work in
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }) {
        self.schedule = schedule
    }

    var isTracking: Bool { origin != nil }

    func begin(_ event: NSEvent) {
        cancel()
        guard event.type == .leftMouseDown, event.clickCount == 1,
              event.modifierFlags.intersection(modifiers).isEmpty else { return }
        origin = event.locationInWindow
    }

    func sample(_ event: NSEvent?) {
        guard let event, event.type == .leftMouseDragged || event.type == .leftMouseUp else { return }
        if !event.modifierFlags.intersection(modifiers).isEmpty { cancel(); return }
        sample(location: event.locationInWindow)
    }

    func sample(location: NSPoint) {
        if let origin, hypot(location.x - origin.x, location.y - origin.y) > 3 { cancel() }
    }

    func finish(target: Double?, seek: @escaping (Double) -> Void) {
        guard origin != nil else { return }
        origin = nil
        guard let target else { return }
        let generation = UUID()
        token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.token == generation else { return }
            self.token = nil
            self.pending = nil
            seek(target)
        }
        pending = work
        schedule(work)
    }

    func cancel() {
        origin = nil
        token = nil
        pending?.cancel()
        pending = nil
    }
}

class PassageTextView: NSTextView {
    private var measuringProposedWidth = false
    var clickInteraction = TranscriptClickInteraction()
    var navigation: TranscriptTextNavigation? {
        didSet { if oldValue != navigation { clickInteraction.cancel() } }
    }
    var seek: ((Double) -> Void)? {
        didSet { if seek == nil { clickInteraction.cancel() } }
    }

    func configureForTranscript() {
        isEditable = false
        isSelectable = true
        isRichText = false
        drawsBackground = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func measuredSize(for width: CGFloat?) -> CGSize? {
        guard let width, width.isFinite, width > 0, let container = textContainer,
              let layout = layoutManager else { return nil }
        let previousSize = container.containerSize
        let trialSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        measuringProposedWidth = true
        if previousSize != trialSize { container.containerSize = trialSize }
        defer {
            // SwiftUI can probe several widths without assigning a new frame.
            if container.containerSize != previousSize { container.containerSize = previousSize }
            measuringProposedWidth = false
        }
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: max(21, ceil(layout.usedRect(for: container).height)))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard !measuringProposedWidth, bounds.width.isFinite, bounds.width > 0, let container = textContainer,
              container.containerSize.width != bounds.width else { return }
        container.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
    }

    override func mouseDown(with event: NSEvent) {
        clickInteraction.begin(event)
        super.mouseDown(with: event)
        // NSTextView may consume drags and mouse-up inside its native selection loop.
        clickInteraction.sample(NSApp?.currentEvent)
        let target = seek == nil || selectedRange().length > 0 ? nil : glyphCharacterIndex(for: event).flatMap(seekTime(at:))
        clickInteraction.finish(target: target) { [weak self] time in
            guard let self, self.window?.isKeyWindow == true,
                  !self.selectedRanges.contains(where: { $0.rangeValue.length > 0 }) else { return }
            self.seek?(time)
        }
    }

    func glyphCharacterIndex(for event: NSEvent, includingLineWhitespace: Bool = false) -> Int? {
        guard let layout = layoutManager, let container = textContainer, layout.numberOfGlyphs > 0 else { return nil }
        let local = convert(event.locationInWindow, from: nil)
        let point = NSPoint(x: local.x - textContainerOrigin.x, y: local.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: point, in: container)
        guard glyph < layout.numberOfGlyphs else { return nil }
        let bounds = includingLineWhitespace ? layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            : layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard bounds.contains(point) else { return nil }
        return layout.characterIndexForGlyph(at: glyph)
    }

    func seekTime(at index: Int) -> Double? {
        navigation?.target(at: index, selectedLength: 0, clickCount: 1, dragged: false, modified: false)
    }

    override func selectionRange(forProposedRange proposedCharRange: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        if clickInteraction.isTracking, let window {
            clickInteraction.sample(location: window.mouseLocationOutsideOfEventStream)
            if proposedCharRange.length > 0 { clickInteraction.cancel() }
        }
        return super.selectionRange(forProposedRange: proposedCharRange, granularity: granularity)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if ranges.contains(where: { $0.rangeValue.length > 0 }) || (!clickInteraction.isTracking && ranges != selectedRanges) {
            clickInteraction.cancel()
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func mouseDragged(with event: NSEvent) {
        clickInteraction.sample(event)
        super.mouseDragged(with: event)
    }

    override func keyDown(with event: NSEvent) {
        clickInteraction.cancel()
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { clickInteraction.cancel() }
        return resigned
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { clickInteraction.cancel() }
        super.viewWillMove(toWindow: newWindow)
    }
}
