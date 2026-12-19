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
    /// Set when a person explicitly saves a name, including one that matches an automatic label.
    public var speakerNameIsUserEdited: Bool?
    public var text: String
    public var isFinal: Bool
    public var origin: TranscriptOrigin
    /// Finalization run that produced this segment, or the run of an edit's original.
    public var revisionID: UUID?
    /// Original live or final segment whose text was corrected.
    public var parentSegmentID: UUID?

    public init(id: UUID = UUID(), start: Double, end: Double, speakerID: String? = nil,
                speakerName: String? = nil, speakerNameIsUserEdited: Bool? = nil, text: String, isFinal: Bool = true,
                origin: TranscriptOrigin = .final, revisionID: UUID? = nil, parentSegmentID: UUID? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.speakerNameIsUserEdited = speakerNameIsUserEdited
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
    public var parentID: UUID?

    public init(id: UUID = UUID(), name: String, color: String = "#527F71", parentID: UUID? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.parentID = parentID
    }
}

public struct SummaryRevision: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var createdAt: Date
    public var modelID: String
    public var transcriptFingerprint: String
    public var content: String
    public var generatedTitle: String?
    public var includedReferences: Bool
    public var style: SummaryStyle
    public var condensedFromSections: Bool

    public init(id: UUID = UUID(), createdAt: Date = Date(), modelID: String, transcriptFingerprint: String,
                content: String, generatedTitle: String? = nil, includedReferences: Bool = false,
                condensedFromSections: Bool = false, style: SummaryStyle = .standard) {
        self.id = id
        self.createdAt = createdAt
        self.modelID = modelID
        self.transcriptFingerprint = transcriptFingerprint
        self.content = content
        self.generatedTitle = generatedTitle
        self.includedReferences = includedReferences
        self.style = style
        self.condensedFromSections = condensedFromSections
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = try data.decode(UUID.self, forKey: .id)
        createdAt = try data.decode(Date.self, forKey: .createdAt)
        modelID = try data.decode(String.self, forKey: .modelID)
        transcriptFingerprint = try data.decode(String.self, forKey: .transcriptFingerprint)
        content = try data.decode(String.self, forKey: .content)
        generatedTitle = try data.decodeIfPresent(String.self, forKey: .generatedTitle)
        includedReferences = try data.decode(Bool.self, forKey: .includedReferences)
        style = try data.decodeIfPresent(SummaryStyle.self, forKey: .style) ?? .standard
        condensedFromSections = try data.decodeIfPresent(Bool.self, forKey: .condensedFromSections) ?? false
    }
}

/// The most recent interruption of a pending pass over saved audio.
public struct LocalFinalizationIssue: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case emptyTail, cancelled, failed }
    public let kind: Kind
    public let message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }

    public static let emptyTail = Self(kind: .emptyTail, message: "남은 구간에서 음성을 다시 확인하지 못했습니다. 실시간 전사를 보존했으니 원음과 대조해 주세요.")
    public static let cancelled = Self(kind: .cancelled, message: "남은 전사를 취소했습니다. 저장된 원본과 실시간 전사는 유지됩니다.")
    public static let missingModel = Self(kind: .failed, message: "전사 모델이 설치되지 않았습니다. 원본 저장을 완료했으며 모델 설치 후 다시 전사할 수 있습니다.")

    fileprivate static let legacyIssues = [emptyTail, cancelled, missingModel]
}

public struct RecordingDocument: Codable, Sendable, Identifiable, Hashable {
    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, updatedAt, duration, status, categoryID, tags, isFavorite, language, modelID
        case audioFiles, segments, summary, notes, attachments, lastError, activeFinalRevisionID, prefersLiveCaptions, speakerRenames
        case contextualSegments, contextualHistory, transcriptionWarnings, summaryRevisions, titleEditedByUser, unversionedSummaries
        case pendingOffset = "pendingLocalFinalizationFrom"
        case localFinalizationIssue
    }

    private struct PendingOffset: Codable, Sendable, Hashable {
        let seconds: Double
        init(_ seconds: Double) { self.seconds = seconds }

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            seconds = try value.decode(Double.self)
            guard seconds.isFinite, seconds >= 0 else {
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid local transcription resume time.")
            }
        }

        func encode(to encoder: Encoder) throws {
            guard seconds.isFinite, seconds >= 0 else { throw LibraryError.invalidDocument }
            var value = encoder.singleValueContainer()
            try value.encode(seconds)
        }
    }

    private var pendingOffset: PendingOffset?
    public private(set) var localFinalizationIssue: LocalFinalizationIssue?
    /// Seconds from the beginning of the saved audio. Zero requests the entire recording.
    public var pendingLocalFinalizationFrom: Double? {
        get { pendingOffset?.seconds }
        set {
            if newValue == nil || newValue != pendingOffset?.seconds { localFinalizationIssue = nil }
            pendingOffset = newValue.map(PendingOffset.init)
        }
    }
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
    // Legacy final segments can have a nil revision ID, the same value used before a first final pass.
    private var prefersLiveCaptions = false
    private struct SpeakerRename: Codable, Sendable, Hashable {
        let origin: TranscriptOrigin
        let revisionID: UUID?
        let speakerID: String
        let name: String?
    }
    private var speakerRenames: [SpeakerRename]?
    public var contextualSegments: [TranscriptSegment]
    public private(set) var contextualHistory: [[TranscriptSegment]] = []
    public var transcriptionWarnings: [String]
    public var summaryRevisions: [SummaryRevision]
    public var titleEditedByUser: Bool
    /// Older summaries have no trustworthy generation timestamp, model or input fingerprint.
    public private(set) var unversionedSummaries: [String] = []

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), updatedAt: Date? = nil,
                duration: Double = 0, status: RecordingStatus = .ready, categoryID: UUID? = nil,
                tags: [String] = [], isFavorite: Bool = false, language: String = "auto",
                modelID: String = "", audioFiles: [AudioAsset] = [], segments: [TranscriptSegment] = [],
                summary: String = "", notes: String = "", attachments: [ReferenceAttachment] = [],
                lastError: String? = nil, activeFinalRevisionID: UUID? = nil,
                contextualSegments: [TranscriptSegment] = [], transcriptionWarnings: [String] = [],
                summaryRevisions: [SummaryRevision] = [], titleEditedByUser: Bool? = nil,
                pendingLocalFinalizationFrom: Double? = nil) {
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
        self.summaryRevisions = summaryRevisions
        self.titleEditedByUser = titleEditedByUser ?? Self.protectLegacyTitle(title, createdAt: createdAt)
        self.pendingOffset = pendingLocalFinalizationFrom.map(PendingOffset.init)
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
        prefersLiveCaptions = try data.decodeIfPresent(Bool.self, forKey: .prefersLiveCaptions) ?? false
        speakerRenames = try data.decodeIfPresent([SpeakerRename].self, forKey: .speakerRenames)
        contextualSegments = try data.decodeIfPresent([TranscriptSegment].self, forKey: .contextualSegments) ?? []
        contextualHistory = try data.decodeIfPresent([[TranscriptSegment]].self, forKey: .contextualHistory) ?? []
        transcriptionWarnings = try data.decodeIfPresent([String].self, forKey: .transcriptionWarnings) ?? []
        summaryRevisions = try data.decodeIfPresent([SummaryRevision].self, forKey: .summaryRevisions) ?? []
        unversionedSummaries = try data.decodeIfPresent([String].self, forKey: .unversionedSummaries) ?? []
        titleEditedByUser = try data.decodeIfPresent(Bool.self, forKey: .titleEditedByUser)
            ?? Self.protectLegacyTitle(title, createdAt: createdAt)
        pendingOffset = try data.decodeIfPresent(PendingOffset.self, forKey: .pendingOffset)
        localFinalizationIssue = try data.decodeIfPresent(LocalFinalizationIssue.self, forKey: .localFinalizationIssue)
        // Earlier builds appended workflow messages to the same list as quality warnings.
        // Match only known messages so provider details and other warnings survive.
        var legacyIssue: LocalFinalizationIssue?
        transcriptionWarnings.removeAll { warning in
            guard let issue = LocalFinalizationIssue.legacyIssues.first(where: { $0.message == warning }) else { return false }
            legacyIssue = issue
            return true
        }
        localFinalizationIssue = pendingOffset == nil ? nil : localFinalizationIssue ?? legacyIssue
    }

    public mutating func recordLocalFinalizationIssue(_ issue: LocalFinalizationIssue) {
        guard pendingOffset != nil else { return }
        localFinalizationIssue = issue
    }

    public var canAcceptSavedLiveCaptions: Bool {
        guard pendingOffset != nil, localFinalizationIssue?.kind == .emptyTail else { return false }
        return displaySegments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public mutating func addTranscriptionWarning(_ message: String) {
        if !transcriptionWarnings.contains(message) { transcriptionWarnings.append(message) }
    }

    private static func protectLegacyTitle(_ title: String, createdAt: Date) -> Bool {
        // Older versions generated this exact title with the system locale and time zone.
        // Preserve ambiguous titles, including imports and titles seen after a locale change.
        guard title.hasPrefix("새 녹음 · ") else { return true }
        return title != "새 녹음 · \(createdAt.formatted(date: .abbreviated, time: .shortened))"
    }

    public mutating func applySummary(_ revision: SummaryRevision, replaceTitle: Bool) {
        guard !summaryRevisions.contains(where: { $0.id == revision.id }) else { return }
        if !summary.isEmpty, summary != summaryRevisions.last?.content, summary != unversionedSummaries.last {
            unversionedSummaries.append(summary)
        }
        summaryRevisions.append(revision)
        summary = revision.content
        if replaceTitle, !titleEditedByUser,
           let suggestion = revision.generatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !suggestion.isEmpty {
            title = suggestion
        }
    }

    public mutating func applyContextualTranscript(_ incoming: [TranscriptSegment], partial: Bool = false) {
        guard !incoming.isEmpty, incoming != contextualSegments else { return }
        if partial && !contextualSegments.isEmpty {
            if !contextualHistory.contains(incoming) { contextualHistory.append(incoming) }
        } else {
            if !contextualSegments.isEmpty, !contextualHistory.contains(contextualSegments) { contextualHistory.append(contextualSegments) }
            contextualSegments = incoming
        }
    }

    public mutating func applyFinalTranscript(_ incoming: [TranscriptSegment], activate: Bool = true) {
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
        if activate { activeFinalRevisionID = revision; prefersLiveCaptions = false }
    }

    public var activeFinalSegments: [TranscriptSegment] {
        prefersLiveCaptions ? [] : segments.filter { $0.origin == .final && $0.revisionID == activeFinalRevisionID }
    }

    public mutating func selectLiveCaptions() -> Bool {
        guard !activeFinalSegments.isEmpty, segments.contains(where: { $0.origin == .live }) else { return false }
        activeFinalRevisionID = nil
        prefersLiveCaptions = true
        return true
    }

    public mutating func selectFinalRevision(_ id: UUID?) -> Bool {
        guard prefersLiveCaptions || activeFinalRevisionID != id,
              segments.contains(where: { $0.origin == .final && $0.revisionID == id }) else { return false }
        activeFinalRevisionID = id
        prefersLiveCaptions = false
        return true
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

    public var displaySegments: [TranscriptSegment] {
        let presentation = transcriptPresentation
        let names = activeSpeakerRenames(origin: presentation.origin)
        guard !names.isEmpty else { return presentation.display }
        return presentation.display.map { segment in
            guard let id = segment.speakerID, let rename = names[id] else { return segment }
            var row = segment
            if let name = rename.name {
                row.speakerName = name
                row.speakerNameIsUserEdited = true
            } else {
                // Keep the original generated label so resetting restores its historical fingerprint.
                if !TranscriptSpeakerLabels.isGenerated(row.speakerName ?? "", for: id) { row.speakerName = nil }
                row.speakerNameIsUserEdited = nil
            }
            return row
        }
    }

    /// Corrections kept separately when new timing or multiple candidates prevent a certain match.
    public var unmatchedEdits: [TranscriptSegment] { transcriptPresentation.unmatched }

    private struct TimeRange: Hashable {
        let start: Double
        let end: Double
        init(_ segment: TranscriptSegment) { start = segment.start; end = segment.end }
    }

    private var transcriptPresentation: (display: [TranscriptSegment], unmatched: [TranscriptSegment], origin: TranscriptOrigin) {
        let finals = activeFinalSegments
        let origin: TranscriptOrigin = finals.isEmpty ? .live : .final
        let base = finals.isEmpty ? segments.filter { $0.origin == .live } : finals
        var edits: [UUID: TranscriptSegment] = [:]
        for edit in segments where edit.origin == .edited {
            edits[edit.parentSegmentID ?? edit.id] = edit
        }
        guard !edits.isEmpty else { return (base.sorted { $0.start < $1.start }, [], origin) }

        let activeIDs = Set(base.map(\.id))
        let orphaned = segments.filter {
            $0.origin == .edited && !activeIDs.contains($0.parentSegmentID ?? $0.id)
                && edits[$0.parentSegmentID ?? $0.id]?.id == $0.id
        }
        let candidates = Dictionary(grouping: orphaned, by: TimeRange.init)
        let slots = Dictionary(grouping: base, by: TimeRange.init)
        var matched = Set<UUID>()
        func present(_ edit: TranscriptSegment, over segment: TranscriptSegment) -> TranscriptSegment {
            var row = edit
            row.start = segment.start
            row.end = segment.end
            row.revisionID = segment.revisionID
            row.speakerID = segment.speakerID
            row.speakerName = segment.speakerName
            row.speakerNameIsUserEdited = segment.speakerNameIsUserEdited
            // Reuse an edit-only name when it still identifies the original speaker.
            if row.speakerName == nil, (edit.parentSegmentID ?? edit.id) == segment.id,
               edit.speakerID == segment.speakerID {
                row.speakerName = edit.speakerName
                row.speakerNameIsUserEdited = edit.speakerNameIsUserEdited
            }
            return row
        }
        let visible = base.map { segment -> TranscriptSegment in
            if let direct = edits[segment.id] { return present(direct, over: segment) }
            let range = TimeRange(segment)
            if slots[range]?.count == 1, let atTime = candidates[range], atTime.count == 1,
               let edit = atTime.first, edit.speakerID == nil || segment.speakerID == nil || edit.speakerID == segment.speakerID {
                matched.insert(edit.id)
                return present(edit, over: segment)
            }
            return segment
        }
        return (visible.sorted { $0.start < $1.start }, orphaned.filter { !matched.contains($0.id) }, origin)
    }

    public func exportTranscript(language: InterfaceLanguage = .ko) -> String {
        exportTranscript(maximumBytes: Int.max, language: language) ?? ""
    }

    private func activeSpeakerRenames(origin: TranscriptOrigin) -> [String: SpeakerRename] {
        let revision = origin == .final ? activeFinalRevisionID : nil
        var names: [String: SpeakerRename] = [:]
        for rename in speakerRenames ?? [] where rename.origin == origin && rename.revisionID == revision {
            names[rename.speakerID] = rename
        }
        return names
    }

    /// Adds a name to the speaker in the selected transcript. An empty name restores automatic numbering.
    @discardableResult
    public mutating func renameSpeaker(in displayedSegment: TranscriptSegment, to name: String?) -> Bool {
        let presentation = transcriptPresentation
        guard let speakerID = displayedSegment.speakerID,
              presentation.display.contains(where: { $0.id == displayedSegment.id && $0.speakerID == speakerID
                  && $0.revisionID == displayedSegment.revisionID && $0.origin == displayedSegment.origin
                  && $0.parentSegmentID == displayedSegment.parentSegmentID }) else { return false }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rename = SpeakerRename(origin: presentation.origin, revisionID: presentation.origin == .final ? activeFinalRevisionID : nil,
                                   speakerID: speakerID, name: trimmed.isEmpty ? nil : trimmed)
        guard activeSpeakerRenames(origin: presentation.origin)[speakerID] != rename else { return true }
        if speakerRenames == nil { speakerRenames = [] }
        speakerRenames?.append(rename)
        return true
    }

    /// Keeps the original summary fingerprint format independent of display language.
    public var transcriptFingerprintInput: String {
        exportTranscript(maximumBytes: Int.max, language: nil) ?? ""
    }

    func exportTranscript(maximumBytes: Int, language: InterfaceLanguage?) -> String? {
        let segments = displaySegments
        let labels = language.map { _ in TranscriptSpeakerLabels(segments: segments) }
        var result = ""
        var remaining = maximumBytes
        for segment in segments {
            let name: String?
            if let labels, let language { name = labels.name(for: segment, language: language) }
            else { name = TranscriptSpeakerLabels.fingerprintName(for: segment) }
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
