import Foundation

public enum AudioSource: String, Codable, Sendable, CaseIterable {
    case microphone, system, mixed, imported
}

public enum RecordingStatus: String, Codable, Sendable, CaseIterable {
    case recording, processing, ready, failed
}

public enum TranscriptOrigin: String, Codable, Sendable, CaseIterable {
    case live, final, edited
}

public struct AudioAsset: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var relativePath: String
    public var source: AudioSource
    public var duration: Double

    public init(id: UUID = UUID(), relativePath: String, source: AudioSource, duration: Double = 0) {
        self.id = id
        self.relativePath = relativePath
        self.source = source
        self.duration = duration
    }
}

public struct TranscriptSegment: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var speakerID: String?
    public var speakerName: String?
    public var text: String
    public var isFinal: Bool
    public var origin: TranscriptOrigin
    /// Finalization run that produced this segment, or the run of an edit's original.
    public var revisionID: UUID?
    /// Original live or final segment whose text was corrected.
    public var parentSegmentID: UUID?

    public init(id: UUID = UUID(), start: Double, end: Double, speakerID: String? = nil,
                speakerName: String? = nil, text: String, isFinal: Bool = true,
                origin: TranscriptOrigin = .final, revisionID: UUID? = nil, parentSegmentID: UUID? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.text = text
        self.isFinal = isFinal
        self.origin = origin
        self.revisionID = revisionID
        self.parentSegmentID = parentSegmentID
    }
}

public struct ReferenceAttachment: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var filename: String
    public var relativePath: String
    public var extractedText: String

    public init(id: UUID = UUID(), filename: String, relativePath: String, extractedText: String = "") {
        self.id = id
        self.filename = filename
        self.relativePath = relativePath
        self.extractedText = extractedText
    }
}

public struct RecordingCategory: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var color: String

    public init(id: UUID = UUID(), name: String, color: String = "#527F71") {
        self.id = id
        self.name = name
        self.color = color
    }
}

public struct RecordingDocument: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var duration: Double
    public var status: RecordingStatus
    public var categoryID: UUID?
    public var tags: [String]
    public var isFavorite: Bool
    public var language: String
    public var modelID: String
    public var audioFiles: [AudioAsset]
    public var segments: [TranscriptSegment]
    public var summary: String
    public var notes: String
    public var attachments: [ReferenceAttachment]
    public var lastError: String?
    public var activeFinalRevisionID: UUID?
    public var contextualSegments: [TranscriptSegment]
    public var transcriptionWarnings: [String]

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), updatedAt: Date? = nil,
                duration: Double = 0, status: RecordingStatus = .ready, categoryID: UUID? = nil,
                tags: [String] = [], isFavorite: Bool = false, language: String = "auto",
                modelID: String = "", audioFiles: [AudioAsset] = [], segments: [TranscriptSegment] = [],
                summary: String = "", notes: String = "", attachments: [ReferenceAttachment] = [],
                lastError: String? = nil, activeFinalRevisionID: UUID? = nil,
                contextualSegments: [TranscriptSegment] = [], transcriptionWarnings: [String] = []) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.duration = duration
        self.status = status
        self.categoryID = categoryID
        self.tags = tags
        self.isFavorite = isFavorite
        self.language = language
        self.modelID = modelID
        self.audioFiles = audioFiles
        self.segments = segments
        self.summary = summary
        self.notes = notes
        self.attachments = attachments
        self.lastError = lastError
        self.activeFinalRevisionID = activeFinalRevisionID
        self.contextualSegments = contextualSegments
        self.transcriptionWarnings = transcriptionWarnings
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = try data.decode(UUID.self, forKey: .id)
        title = try data.decode(String.self, forKey: .title)
        createdAt = try data.decode(Date.self, forKey: .createdAt)
        updatedAt = try data.decode(Date.self, forKey: .updatedAt)
        duration = try data.decode(Double.self, forKey: .duration)
        status = try data.decode(RecordingStatus.self, forKey: .status)
        categoryID = try data.decodeIfPresent(UUID.self, forKey: .categoryID)
        tags = try data.decode([String].self, forKey: .tags)
        isFavorite = try data.decode(Bool.self, forKey: .isFavorite)
        language = try data.decode(String.self, forKey: .language)
        modelID = try data.decode(String.self, forKey: .modelID)
        audioFiles = try data.decode([AudioAsset].self, forKey: .audioFiles)
        segments = try data.decode([TranscriptSegment].self, forKey: .segments)
        summary = try data.decode(String.self, forKey: .summary)
        notes = try data.decode(String.self, forKey: .notes)
        attachments = try data.decode([ReferenceAttachment].self, forKey: .attachments)
        lastError = try data.decodeIfPresent(String.self, forKey: .lastError)
        activeFinalRevisionID = try data.decodeIfPresent(UUID.self, forKey: .activeFinalRevisionID)
        contextualSegments = try data.decodeIfPresent([TranscriptSegment].self, forKey: .contextualSegments) ?? []
        transcriptionWarnings = try data.decodeIfPresent([String].self, forKey: .transcriptionWarnings) ?? []
    }

    public mutating func applyFinalTranscript(_ incoming: [TranscriptSegment]) {
        guard !incoming.isEmpty else { return }
        let revision = UUID()
        var knownIDs = Set(segments.map(\.id))
        for var segment in incoming {
            if !knownIDs.insert(segment.id).inserted {
                segment.id = UUID()
                knownIDs.insert(segment.id)
            }
            segment.origin = .final
            segment.isFinal = true
            segment.revisionID = revision
            segment.parentSegmentID = nil
            segments.append(segment)
        }
        activeFinalRevisionID = revision
    }

    public mutating func editSegment(id: UUID, text: String) throws {
        guard var corrected = segments.last(where: { $0.id == id }) else { throw LibraryError.missingSegment }
        corrected.parentSegmentID = corrected.parentSegmentID ?? id
        corrected.id = UUID()
        corrected.origin = .edited
        corrected.isFinal = true
        corrected.text = text
        segments.append(corrected)
    }

    public var displaySegments: [TranscriptSegment] { transcriptPresentation.display }

    /// Corrections kept separately when new timing or multiple candidates prevent a certain match.
    public var unmatchedEdits: [TranscriptSegment] { transcriptPresentation.unmatched }

    private struct TimeRange: Hashable {
        let start: Double
        let end: Double
        init(_ segment: TranscriptSegment) { start = segment.start; end = segment.end }
    }

    private var transcriptPresentation: (display: [TranscriptSegment], unmatched: [TranscriptSegment]) {
        let finals = segments.filter { $0.origin == .final && $0.revisionID == activeFinalRevisionID }
        let base = finals.isEmpty ? segments.filter { $0.origin == .live } : finals
        var edits: [UUID: TranscriptSegment] = [:]
        for edit in segments where edit.origin == .edited {
            edits[edit.parentSegmentID ?? edit.id] = edit
        }
        guard !edits.isEmpty else { return (base.sorted { $0.start < $1.start }, []) }

        let activeIDs = Set(base.map(\.id))
        let orphaned = segments.filter {
            $0.origin == .edited && !activeIDs.contains($0.parentSegmentID ?? $0.id)
                && edits[$0.parentSegmentID ?? $0.id]?.id == $0.id
        }
        let candidates = Dictionary(grouping: orphaned, by: TimeRange.init)
        let slots = Dictionary(grouping: base, by: TimeRange.init)
        var matched = Set<UUID>()
        let visible = base.map { segment -> TranscriptSegment in
            if let direct = edits[segment.id] { return direct }
            let range = TimeRange(segment)
            if slots[range]?.count == 1, let atTime = candidates[range], atTime.count == 1,
               let edit = atTime.first, edit.speakerID == nil || segment.speakerID == nil || edit.speakerID == segment.speakerID {
                matched.insert(edit.id)
                return edit
            }
            return segment
        }
        return (visible.sorted { $0.start < $1.start }, orphaned.filter { !matched.contains($0.id) })
    }

    public func exportTranscript() -> String {
        exportTranscript(maximumBytes: Int.max) ?? ""
    }

    func exportTranscript(maximumBytes: Int) -> String? {
        var result = ""
        var remaining = maximumBytes
        for segment in displaySegments {
            let name = segment.speakerName ?? segment.speakerID
            guard segment.text.utf8.count <= remaining, (name?.utf8.count ?? 0) <= remaining else { return nil }
            let speaker = name.map { " \($0):" } ?? ""
            let line = "\(result.isEmpty ? "" : "\n")[\(Self.timestamp(segment.start))]\(speaker) \(segment.text)"
            guard line.utf8.count <= remaining else { return nil }
            remaining -= line.utf8.count
            result += line
        }
        return result
    }

    static func timestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "--:--" }
        let whole = Int(seconds)
        return String(format: "%02lld:%02lld:%02lld", whole / 3600, (whole / 60) % 60, whole % 60)
    }

    public func matches(_ query: String) -> Bool {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return true }
        func contains(_ value: String) -> Bool {
            value.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        return contains(title) || contains(notes) || contains(summary) || tags.contains(where: contains)
            || segments.contains { contains($0.text) }
    }
}
