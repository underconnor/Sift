import Foundation

/// Display numbers follow first appearance in the selected transcript. Each part's IDs are independent.
public struct TranscriptSpeakerLabels: Sendable {
    private var numbers: [String: Int] = [:]

    public init(segments: [TranscriptSegment]) {
        for segment in segments {
            if let id = segment.speakerID, numbers[id] == nil { numbers[id] = numbers.count + 1 }
        }
    }

    public func name(for segment: TranscriptSegment, language: InterfaceLanguage) -> String? {
        let name = segment.speakerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if segment.speakerNameIsUserEdited == true, !name.isEmpty { return segment.speakerName }
        guard let id = segment.speakerID else { return name.isEmpty ? nil : name }
        if !name.isEmpty, !Self.isGenerated(name, for: id) { return name }
        guard let number = numbers[id] else { return nil }
        return language.text("화자 \(number)", "Speaker \(number)")
    }

    /// Historical fingerprints use raw names. Distinguish a manual override when the
    /// same stored string would otherwise be localized, renumbered or trimmed.
    static func fingerprintName(for segment: TranscriptSegment) -> String? {
        guard segment.speakerNameIsUserEdited == true, let name = segment.speakerName else {
            return segment.speakerName ?? segment.speakerID
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != name || segment.speakerID.map({ isGenerated(trimmed, for: $0) }) == true else { return name }
        return "\u{0}manual\u{0}\(name)"
    }

    static func isGenerated(_ name: String, for id: String) -> Bool {
        if id.hasPrefix("local-"), let suffix = id.split(separator: "-").last {
            return name == "화자 \(suffix)" || name == "Speaker \(suffix)"
        }
        if id.hasPrefix("part-"), let split = id.firstIndex(of: ":") {
            let part = id[id.index(id.startIndex, offsetBy: 5)..<split]
            let speaker = id[id.index(after: split)...]
            return name == "구간 \(part) · 화자 \(speaker)" || name == "Part \(part) · Speaker \(speaker)"
        }
        return false
    }
}
