import Foundation

/// A presentation of consecutive segments from one selected transcript.
public struct TranscriptParagraph: Identifiable, Equatable, Sendable {
    public private(set) var segments: [TranscriptSegment]
    public private(set) var text: String
    public private(set) var end: Double

    public var representative: TranscriptSegment { segments[0] }
    /// Follows the original first segment when its visible text is corrected.
    public var id: UUID { representative.parentSegmentID ?? representative.id }
    public var start: Double { representative.start }
    public var memberIDs: [UUID] { segments.map(\.id) }
    public var isProvisional: Bool { segments.contains { !$0.isFinal } }

    // A correction points to its original segment but doesn't carry that segment's origin.
    private var source: TranscriptOrigin?
    private static let closingDelimiters = ")]}”’」』）】》"
    private static let attachedPunctuation = ",.;:!?…，。；：！？、" + closingDelimiters

    private static func source(of segment: TranscriptSegment) -> TranscriptOrigin? {
        segment.origin == .edited && segment.parentSegmentID != nil ? nil : segment.origin
    }

    private init(_ segment: TranscriptSegment, text: String) {
        segments = [segment]
        self.text = text
        end = segment.end
        source = Self.source(of: segment)
    }

    /// Accepts the transcript in display order. Every input member appears exactly once.
    public static func group(_ segments: [TranscriptSegment]) -> [Self] {
        guard let first = segments.first else { return [] }
        var paragraphs: [Self] = []
        var current = Self(first, text: first.text.trimmingCharacters(in: .whitespacesAndNewlines))
        for segment in segments.dropFirst() {
            let fragment = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if current.canAppend(segment, fragment: fragment) {
                current.append(segment, fragment: fragment)
            } else {
                paragraphs.append(current)
                current = Self(segment, text: fragment)
            }
        }
        paragraphs.append(current)
        return paragraphs
    }

    private func canAppend(_ segment: TranscriptSegment, fragment: String) -> Bool {
        guard segment.speakerID == representative.speakerID,
              segment.speakerName == representative.speakerName,
              (segment.speakerNameIsUserEdited == true) == (representative.speakerNameIsUserEdited == true),
              segment.revisionID == representative.revisionID,
              segment.start >= segments[segments.count - 1].start,
              segment.start - end < 3 else { return false }
        if let source, let incoming = Self.source(of: segment), source != incoming { return false }

        // Prefer a sentence ending once the paragraph is substantial. The hard limits
        // also bound uninterrupted speech when the recognizer omits punctuation.
        let characterCount = text.count
        guard max(end, segment.end) - start <= 48, characterCount + fragment.count + 1 <= 420 else { return false }
        if (end - start >= 24 || characterCount >= 220), !fragment.allSatisfy(Self.attachedPunctuation.contains) {
            let last = text.reversed().first { !Self.closingDelimiters.contains($0) && $0 != "\"" && $0 != "'" }
            if let last, ".?!…。！？".contains(last) { return false }
        }
        return true
    }

    private mutating func append(_ segment: TranscriptSegment, fragment: String) {
        if let first = fragment.first, let last = text.last,
           !Self.attachedPunctuation.contains(first), !"([{“‘「『（【《".contains(last) {
            text.append(" ")
        }
        text.append(contentsOf: fragment)
        end = max(end, segment.end)
        source = source ?? Self.source(of: segment)
        segments.append(segment)
    }
}
