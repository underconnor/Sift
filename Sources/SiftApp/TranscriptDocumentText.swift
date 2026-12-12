import AppKit
import SwiftUI
import SiftCore

/// A single native selection spans all visible paragraphs in a saved transcript.
struct TranscriptDocumentText: NSViewRepresentable {
    @Environment(\.interfaceLanguage) private var language
    let paragraphs: [TranscriptParagraph]
    let speakerNames: [UUID: String]
    let query: String
    let showsTimeline: Bool
    var playingSegmentID: UUID? = nil
    var seek: ((Double) -> Void)? = nil
    var play: ((TranscriptSegment) -> Void)? = nil
    var edit: ((TranscriptParagraph) -> Void)? = nil
    var rename: ((TranscriptParagraph) -> Void)? = nil
    var inspect: ((TranscriptSegment) -> Void)? = nil
    var focusParagraph: ((UUID) -> Void)? = nil

    func makeNSView(context: Context) -> TranscriptDocumentTextView {
        let view = TranscriptDocumentTextView()
        view.configureForTranscript()
        return view
    }

    func updateNSView(_ view: TranscriptDocumentTextView, context: Context) {
        view.seek = seek
        view.play = play
        view.edit = edit
        view.rename = rename
        view.inspect = inspect
        view.focusParagraph = focusParagraph
        view.display(.init(paragraphs: paragraphs, speakerNames: speakerNames, query: query,
                           showsTimeline: showsTimeline, language: language), playingSegmentID: playingSegmentID)
        view.setAccessibilityLabel(language.text("전사문", "Transcript"))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TranscriptDocumentTextView, context: Context) -> CGSize? {
        nsView.measuredSize(for: proposal.width)
    }

    static func dismantleNSView(_ view: TranscriptDocumentTextView, coordinator: ()) {
        view.seek = nil
        view.focusParagraph = nil
    }
}

struct TranscriptDocumentContent: Equatable {
    let paragraphs: [TranscriptParagraph]
    let speakerNames: [UUID: String]
    let query: String
    let showsTimeline: Bool
    let language: InterfaceLanguage
}

@MainActor
final class TranscriptDocumentLayout {
    struct Passage {
        let start: Int
        let bodyStart: Int
        let timestamp: NSRange?
        let paragraph: TranscriptParagraph
        let segments: [(range: NSRange, segment: TranscriptSegment)]
    }
    let content: TranscriptDocumentContent
    let text: NSAttributedString
    private var passages: [Passage] = []
    private(set) var segmentRanges: [UUID: NSRange] = [:]
    private var badgeRanges: [NSRange] = []

    init(_ content: TranscriptDocumentContent) {
        self.content = content
        let result = NSMutableAttributedString()
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: style
        ]
        let heading: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor
        ]
        var previousID: String?, previousName: String?
        for paragraph in content.paragraphs {
            if !passages.isEmpty { result.append(NSAttributedString(string: "\n\n", attributes: body)) }
            let start = result.length
            var labels: [String] = []
            let name = content.speakerNames[paragraph.id]
            let speakerID = paragraph.representative.speakerID
            if let name, name != previousName || speakerID != previousID { labels.append(name) }
            previousID = speakerID
            previousName = name
            let timestamp = content.showsTimeline ? durationLabel(paragraph.start) : nil
            if let timestamp { labels.append(timestamp) }
            result.append(NSAttributedString(string: labels.joined(separator: "  ·  "), attributes: heading))
            let timestampRange = timestamp.map {
                let length = ($0 as NSString).length
                return NSRange(location: result.length - length, length: length)
            }
            var badges: [String] = []
            if paragraph.segments.contains(where: { $0.origin == .edited }) {
                badges.append(content.language.text("수정됨", "Edited"))
            }
            if paragraph.isProvisional { badges.append(content.language.text("인식 중", "Listening")) }
            if !badges.isEmpty {
                let prefix = labels.isEmpty ? "" : "  ·  "
                let badgeStart = result.length
                result.append(NSAttributedString(string: prefix + badges.joined(separator: "  ·  "), attributes: heading))
                // A badges-only heading has no spoken or identifying text to copy.
                badgeRanges.append(NSRange(location: badgeStart, length: result.length - badgeStart + (labels.isEmpty ? 1 : 0)))
            }
            if !labels.isEmpty || !badges.isEmpty { result.append(NSAttributedString(string: "\n", attributes: heading)) }
            let offset = result.length
            result.append(NSAttributedString(string: paragraph.text, attributes: body))
            let string = paragraph.text as NSString
            var cursor = 0
            var runs: [(NSRange, TranscriptSegment)] = []
            for segment in paragraph.segments {
                let fragment = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !fragment.isEmpty else { continue }
                let match = string.range(of: fragment, range: NSRange(location: cursor, length: string.length - cursor))
                guard match.location != NSNotFound else { continue }
                cursor = NSMaxRange(match)
                let range = NSRange(location: offset + match.location, length: match.length)
                runs.append((range, segment))
                segmentRanges[segment.id] = range
                if let parentID = segment.parentSegmentID { segmentRanges[parentID] = range }
            }
            passages.append(Passage(start: start, bodyStart: offset, timestamp: timestampRange,
                                    paragraph: paragraph, segments: runs))
        }
        if !content.query.isEmpty {
            let string = result.string as NSString
            var cursor = 0
            while cursor < string.length {
                let range = string.range(of: content.query, options: [.caseInsensitive, .diacriticInsensitive],
                                         range: NSRange(location: cursor, length: string.length - cursor))
                guard range.location != NSNotFound, range.length > 0 else { break }
                result.addAttributes([.backgroundColor: NSColor.findHighlightColor, .foregroundColor: NSColor.black], range: range)
                cursor = NSMaxRange(range)
            }
        }
        text = result
    }

    func passage(at index: Int) -> Passage? {
        guard index >= 0, index <= text.length, !passages.isEmpty else { return nil }
        var lo = 0, hi = passages.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if passages[mid].start <= index { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? passages[lo - 1] : nil
    }

    func segment(at index: Int) -> TranscriptSegment? {
        passage(at: index)?.segments.first(where: { NSLocationInRange(index, $0.range) })?.segment
    }

    private func mappedIndex(_ index: Int, from old: TranscriptDocumentLayout) -> Int? {
        guard let previous = old.passage(at: index) else { return nil }
        if let run = previous.segments.first(where: { NSLocationInRange(index, $0.range) })
            ?? previous.segments.last(where: { NSMaxRange($0.range) == index }),
           let newRange = segmentRanges[run.segment.parentSegmentID ?? run.segment.id] {
            return newRange.location + min(index - run.range.location, newRange.length)
        }
        guard let new = passages.first(where: { $0.paragraph.id == previous.paragraph.id }) else { return nil }
        if index < previous.bodyStart { return min(new.bodyStart, new.start + index - previous.start) }
        return new.bodyStart + min(index - previous.bodyStart, (new.paragraph.text as NSString).length)
    }

    func remap(_ selection: NSRange, from old: TranscriptDocumentLayout?) -> NSRange {
        guard let old, selection.location != NSNotFound, NSMaxRange(selection) <= old.text.length else {
            return NSRange(location: 0, length: 0)
        }
        if old.text.string == text.string { return selection }
        let start = mappedIndex(selection.location, from: old)
        let end = mappedIndex(NSMaxRange(selection), from: old)
        let location = start ?? end ?? 0
        return NSRange(location: location, length: max(0, (end ?? location) - location))
    }

    /// Preserve the paragraph breaks, speaker and timestamps. Only the rendered badge ranges disappear.
    func textWithoutBadges(in selections: [NSRange]) -> String? {
        var removedBadge = false
        let value = text.string as NSString
        let parts = selections.compactMap { selection -> String? in
            guard selection.location != NSNotFound, NSMaxRange(selection) <= value.length else { return nil }
            let part = NSMutableString(string: value.substring(with: selection))
            for badge in badgeRanges.reversed() {
                let overlap = NSIntersectionRange(badge, selection)
                if overlap.length > 0 {
                    part.deleteCharacters(in: NSRange(location: overlap.location - selection.location, length: overlap.length))
                    removedBadge = true
                }
            }
            return part as String
        }
        return removedBadge ? parts.joined(separator: "\n") : nil
    }
}

final class TranscriptDocumentTextView: PassageTextView {
    private(set) var documentLayout: TranscriptDocumentLayout?
    var play: ((TranscriptSegment) -> Void)?
    var edit: ((TranscriptParagraph) -> Void)?
    var rename: ((TranscriptParagraph) -> Void)?
    var inspect: ((TranscriptSegment) -> Void)?
    var focusParagraph: ((UUID) -> Void)?
    private var focusedID: UUID?
    private var playingID: UUID?
    private var changingText = false
    private var measuredSizes: [CGFloat: CGSize] = [:]

    func display(_ content: TranscriptDocumentContent, playingSegmentID: UUID?) {
        if documentLayout?.content != content {
            clickInteraction.cancel()
            changingText = true
            let rendered = TranscriptDocumentLayout(content)
            let selection = rendered.remap(selectedRange(), from: documentLayout)
            updatePlayingSegment(nil)
            documentLayout = rendered
            textStorage?.setAttributedString(rendered.text)
            setSelectedRange(selection)
            measuredSizes.removeAll()
            invalidateIntrinsicContentSize()
            changingText = false
            DispatchQueue.main.async { [weak self, weak rendered] in
                guard let self, let rendered, self.documentLayout === rendered else { return }
                self.reportFocus()
            }
        }
        updatePlayingSegment(playingSegmentID)
    }

    private func updatePlayingSegment(_ id: UUID?) {
        guard playingID != id else { return }
        if let playingID, let old = documentLayout?.segmentRanges[playingID] {
            layoutManager?.removeTemporaryAttribute(.underlineStyle, forCharacterRange: old)
        }
        playingID = id
        if let id, let range = documentLayout?.segmentRanges[id] {
            layoutManager?.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: range)
        }
    }

    override func measuredSize(for width: CGFloat?) -> CGSize? {
        guard let width, width.isFinite, width > 0 else { return nil }
        if let cached = measuredSizes[width] { return cached }
        guard let size = super.measuredSize(for: width) else { return nil }
        if measuredSizes.count >= 4 { measuredSizes.removeAll() }
        measuredSizes[width] = size
        return size
    }

    override func seekTime(at index: Int) -> Double? {
        if let passage = documentLayout?.passage(at: index), let timestamp = passage.timestamp,
           NSLocationInRange(index, timestamp) { return passage.paragraph.start }
        return documentLayout?.segment(at: index)?.start
    }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        // Plain NSTextView copy on older AppKit uses the legacy string pasteboard type.
        if type == .string || type.rawValue == "NSStringPboardType",
           let plain = documentLayout?.textWithoutBadges(in: selectedRanges.map(\.rangeValue)) {
            return pasteboard.setString(plain, forType: type)
        }
        return super.writeSelection(to: pasteboard, type: type)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !changingText, !stillSelecting { reportFocus() }
    }

    private func reportFocus() {
        guard let focusParagraph, let id = documentLayout?.passage(at: selectedRange().location)?.paragraph.id,
              id != focusedID else { return }
        focusedID = id
        focusParagraph(id)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        if let index = glyphCharacterIndex(for: event, includingLineWhitespace: true) { addDocumentActions(to: menu, at: index) }
        return menu
    }

    private enum Action: Int { case edit, rename, inspect, play }

    func addDocumentActions(to menu: NSMenu, at index: Int) {
        guard let documentLayout, let hit = documentLayout.passage(at: index) else { return }
        let language = documentLayout.content.language
        let paragraph = hit.paragraph
        let initialCount = menu.items.count
        func add(_ action: Action, _ title: String) {
            if initialCount > 0, initialCount == menu.items.count { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: title, action: #selector(performDocumentAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action.rawValue
            item.representedObject = MenuTarget(layout: documentLayout, index: index)
        }
        if edit != nil { add(.edit, language.text("구간별 전사 수정…", "Edit transcript passages…")) }
        if rename != nil, paragraph.representative.speakerID != nil { add(.rename, language.text("화자 이름 바꾸기…", "Rename speaker…")) }
        if inspect != nil, documentLayout.segment(at: index)?.parentSegmentID != nil { add(.inspect, language.text("원래 발화 보기", "View original passage")) }
        if play != nil { add(.play, language.text("여기부터 재생", "Play from here")) }
    }

    private struct MenuTarget {
        weak var layout: TranscriptDocumentLayout?
        let index: Int
    }

    @objc private func performDocumentAction(_ item: NSMenuItem) {
        guard let hit = item.representedObject as? MenuTarget, let layout = documentLayout,
              hit.layout === layout, let paragraph = layout.passage(at: hit.index)?.paragraph,
              let action = Action(rawValue: item.tag) else { return }
        switch action {
        case .edit: edit?(paragraph)
        case .rename: rename?(paragraph)
        case .inspect:
            if let segment = layout.segment(at: hit.index) { inspect?(segment) }
        case .play: play?(layout.segment(at: hit.index) ?? paragraph.representative)
        }
    }
}
