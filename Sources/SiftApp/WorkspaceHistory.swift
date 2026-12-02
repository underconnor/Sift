import Foundation
import SiftCore

enum TranscriptHistoryChoice {
    case live
    case final(UUID?)
    case reference([TranscriptSegment])

    func apply(to document: inout RecordingDocument) -> Bool {
        switch self {
        case .live:
            return document.selectLiveCaptions()
        case .final(let id):
            return document.selectFinalRevision(id)
        case .reference(let segments):
            guard !segments.isEmpty, segments != document.contextualSegments,
                  document.contextualHistory.contains(segments) else { return false }
            document.applyContextualTranscript(segments)
            return true
        }
    }
}

extension WorkspaceModel {
    func canChangeTranscriptHistory(id: UUID) -> Bool {
        guard let document = documents.first(where: { $0.id == id }) else { return false }
        return id != recordingID && document.status != .recording && document.status != .processing
            && !busyRecordings.contains(id) && !referenceWork.contains(id) && pendingCloudSaves[id] == nil
            && localTasks[id] == nil && cloudTasks[id] == nil
    }

    @discardableResult
    func restoreTranscriptHistory(id: UUID, choice: TranscriptHistoryChoice) -> Bool {
        guard canChangeTranscriptHistory(id: id), var snapshot = documents.first(where: { $0.id == id }),
              choice.apply(to: &snapshot) else { return false }
        var changed = false
        let saved = patch(id: id) { document in
            guard document.status != .recording && document.status != .processing else { return }
            changed = choice.apply(to: &document)
        }
        return saved && changed
    }
}
