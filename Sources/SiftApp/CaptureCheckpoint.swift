import Foundation
import SiftCore

/// The store acquires its exclusive lock before the closure runs. Check
/// cancellation *inside* that lock to avoid a queued snapshot overwriting a
/// newer user edit or the final result. Only capture-owned fields are changed.
struct CaptureCheckpoint: Sendable {
    let id: UUID
    let duration: TimeInterval
    let segments: [TranscriptSegment]

    func save(in store: LibraryStore) async throws {
        try Task.checkCancellation()
        try store.update(id: id) { document in
            try Task.checkCancellation()
            guard document.status == .recording else { throw CancellationError() }
            document.duration = max(document.duration, duration)
            document.segments = segments
        }
    }
}
