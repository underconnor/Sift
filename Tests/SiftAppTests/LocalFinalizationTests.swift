import XCTest
import SiftCore
@testable import SiftApp

@MainActor
final class LocalFinalizationTests: XCTestCase {
    func testFloatingStatusReflectsPersistedPendingFailureAndCancellation() throws {
        var document = RecordingDocument(title: "Pending", segments: [.init(start: 0, end: 3, text: "Saved", origin: .live)],
                                         pendingLocalFinalizationFrom: 0)
        let (model, _) = try workspace(for: document)
        model.lastRecordedID = document.id
        model.localAI.captionStatus = "남은 전사 정리 중…"
        XCTAssertTrue(model.localCaptionStatus.contains("전사 마무리 대기"))
        for issue in [LocalFinalizationIssue.cancelled, .missingModel, .emptyTail] {
            document.recordLocalFinalizationIssue(issue)
            XCTAssertTrue(model.patch(id: document.id) { $0.recordLocalFinalizationIssue(issue) })
            XCTAssertEqual(model.localCaptionStatus, issue.message)
            XCTAssertFalse(model.localCaptionStatus.contains("정리 중"))
        }
    }

    func testAcceptingStoredCaptionsPreservesEverySegmentAndUserEdit() async throws {
        let original = TranscriptSegment(start: 3, end: 6, text: "Original caption", isFinal: false, origin: .live)
        var document = RecordingDocument(title: "My title", audioFiles: [.init(relativePath: "microphone.caf", source: .microphone)],
                                         segments: [original], summary: "My summary", notes: "My notes",
                                         transcriptionWarnings: ["Review the names."], pendingLocalFinalizationFrom: 3)
        try document.editSegment(id: original.id, text: "Corrected caption")
        let (model, store) = try workspace(for: document)
        XCTAssertFalse(model.commitFinalizationTail([], id: document.id, from: 3, baseRevisionID: nil))
        XCTAssertFalse(model.commitFinalizationTail([], id: document.id, from: 3, baseRevisionID: nil))
        let awaitingChoice = try store.load(id: document.id)
        XCTAssertEqual(awaitingChoice.localFinalizationIssue, .emptyTail)
        XCTAssertEqual(awaitingChoice.transcriptionWarnings, document.transcriptionWarnings)
        XCTAssertTrue(awaitingChoice.canAcceptSavedLiveCaptions)
        XCTAssertTrue(model.acceptSavedLiveCaptions(id: document.id))
        let saved = try store.load(id: document.id)
        XCTAssertNil(saved.pendingLocalFinalizationFrom)
        XCTAssertNil(saved.localFinalizationIssue)
        XCTAssertEqual(saved.segments, document.segments)
        XCTAssertEqual(saved.activeFinalRevisionID, document.activeFinalRevisionID)
        XCTAssertEqual(saved.displaySegments, document.displaySegments)
        XCTAssertEqual(saved.audioFiles, document.audioFiles)
        XCTAssertEqual(saved.notes, document.notes)
        XCTAssertEqual(saved.summary, document.summary)
        XCTAssertEqual(saved.transcriptionWarnings, document.transcriptionWarnings)
        XCTAssertFalse(model.acceptSavedLiveCaptions(id: document.id))
    }

    func testSuccessfulRetryClearsOnlyScopedIssueAndIgnoresObsoleteCompletion() async throws {
        let head = TranscriptSegment(start: 0, end: 2, text: "Head", origin: .live)
        let live = TranscriptSegment(start: 2, end: 4, text: "Live tail", isFinal: false, origin: .live)
        let final = TranscriptSegment(start: 2, end: 4, text: "Final tail")
        var document = RecordingDocument(title: "Pending", segments: [head, live], transcriptionWarnings: ["Quality warning"],
                                         pendingLocalFinalizationFrom: 2)
        try document.editSegment(id: head.id, text: "Corrected head")
        let (model, store) = try workspace(for: document)
        XCTAssertFalse(model.commitFinalizationTail([], id: document.id, from: 2, baseRevisionID: nil))
        XCTAssertTrue(model.commitFinalizationTail([final], id: document.id, from: 2, baseRevisionID: nil))
        XCTAssertFalse(model.commitFinalizationTail([], id: document.id, from: 2, baseRevisionID: nil))
        let saved = try store.load(id: document.id)
        XCTAssertNil(saved.pendingLocalFinalizationFrom)
        XCTAssertNil(saved.localFinalizationIssue)
        XCTAssertEqual(saved.transcriptionWarnings, ["Quality warning"])
        XCTAssertEqual(saved.displaySegments.map(\.text), ["Corrected head", "Final tail"])
        XCTAssertTrue(document.segments.allSatisfy(saved.segments.contains))
    }

    func testAcceptanceChecksBusyAndLatestPersistedIssue() async throws {
        var document = RecordingDocument(title: "Pending", segments: [.init(start: 0, end: 3, text: "Caption", origin: .live)],
                                         pendingLocalFinalizationFrom: 0)
        document.recordLocalFinalizationIssue(.emptyTail)
        let (model, store) = try workspace(for: document)
        model.busyRecordings.insert(document.id)
        XCTAssertFalse(model.acceptSavedLiveCaptions(id: document.id))
        model.busyRecordings.remove(document.id)
        document.recordLocalFinalizationIssue(.cancelled)
        try store.save(document)
        XCTAssertFalse(model.acceptSavedLiveCaptions(id: document.id))
        XCTAssertEqual(try store.load(id: document.id).localFinalizationIssue, .cancelled)
        XCTAssertEqual(try store.load(id: document.id).pendingLocalFinalizationFrom, 0)
    }

    func testLegacyRetryNoticesMoveToSingleScopedIssueAndPreserveQualityWarnings() throws {
        let quality = "원음과 함께 이름을 확인하세요."
        let document = RecordingDocument(title: "Pending", transcriptionWarnings: [
            LocalFinalizationIssue.cancelled.message, quality, LocalFinalizationIssue.emptyTail.message,
            LocalFinalizationIssue.emptyTail.message, "남은 구간의 사용자 경고"
        ], pendingLocalFinalizationFrom: 0)
        var migrated = try JSONDecoder().decode(RecordingDocument.self, from: JSONEncoder().encode(document))
        XCTAssertEqual(migrated.localFinalizationIssue, .emptyTail)
        XCTAssertEqual(migrated.transcriptionWarnings, [quality, "남은 구간의 사용자 경고"])
        migrated.recordLocalFinalizationIssue(.cancelled)
        migrated.recordLocalFinalizationIssue(.cancelled)
        migrated.addTranscriptionWarning(quality)
        let saved = try JSONDecoder().decode(RecordingDocument.self, from: JSONEncoder().encode(migrated))
        XCTAssertEqual(saved.localFinalizationIssue, .cancelled)
        XCTAssertEqual(saved.transcriptionWarnings, migrated.transcriptionWarnings)
        migrated.pendingLocalFinalizationFrom = nil
        XCTAssertNil(migrated.localFinalizationIssue)
        XCTAssertEqual(migrated.transcriptionWarnings, [quality, "남은 구간의 사용자 경고"])
    }

    func testSummaryCompletionRespectsNavigationAndAutomaticRequests() async throws {
        let first = RecordingDocument(title: "First"), other = RecordingDocument(title: "Other")
        let (model, store) = try workspace(for: first, additional: [other])
        func complete(_ request: UUID?) {
            let revision = SummaryRevision(modelID: "fixture", transcriptFingerprint: "hash", content: "Saved summary")
            XCTAssertTrue(model.saveGeneratedSummary(revision, id: first.id, replaceTitle: false, navigationID: request))
        }
        model.tab = .notes
        complete(nil)
        XCTAssertEqual(model.tab, .notes)
        let beforeTabChange = model.documentNavigationID
        model.tab = .references
        model.tab = .notes
        complete(beforeTabChange)
        XCTAssertEqual(model.tab, .notes)
        let beforeSelectionChange = model.documentNavigationID
        model.selection = other.id
        complete(beforeSelectionChange)
        XCTAssertEqual(model.selection, other.id)
        XCTAssertEqual(model.tab, .notes)
        model.selection = first.id
        complete(model.documentNavigationID)
        XCTAssertEqual(model.tab, .summary)
        XCTAssertEqual(try store.load(id: first.id).summaryRevisions.count, 4)
        XCTAssertTrue(try store.load(id: other.id).summaryRevisions.isEmpty)
    }

    func testResumePreservesEditedLivePrefixWithoutDuplicatingIt() throws {
        let original = TranscriptSegment(start: 0, end: 3, text: "Original phrase", origin: .live)
        var document = RecordingDocument(title: "Pending", segments: [original], pendingLocalFinalizationFrom: 3)
        try document.editSegment(id: original.id, text: "Corrected phrase")
        let prefix = WorkspaceModel.finalizationPrefix(of: document, through: 3)
        document.applyFinalTranscript(prefix + [.init(start: 3, end: 5, text: "New tail")])
        XCTAssertEqual(document.displaySegments.map(\.text), ["Corrected phrase", "New tail"])
        XCTAssertEqual(document.displaySegments.first?.origin, .edited)
        XCTAssertTrue(document.unmatchedEdits.isEmpty)
        XCTAssertTrue(document.segments.contains(original))
    }

    func testResumeExcludesHistoricalFinalRevisions() throws {
        var document = RecordingDocument(title: "Pending")
        document.applyFinalTranscript([.init(start: 0, end: 3, text: "Old recognition")])
        document.applyFinalTranscript([.init(start: 0, end: 3, text: "Current recognition")])
        let current = try XCTUnwrap(document.displaySegments.first)
        try document.editSegment(id: current.id, text: "User correction")
        let prefix = WorkspaceModel.finalizationPrefix(of: document, through: 3)
        XCTAssertEqual(prefix.map(\.text), ["Current recognition"])
        document.applyFinalTranscript(prefix + [.init(start: 3, end: 4, text: "Tail")])
        XCTAssertEqual(document.displaySegments.map(\.text), ["User correction", "Tail"])
        XCTAssertEqual(document.displaySegments.first?.origin, .edited)
        XCTAssertTrue(document.unmatchedEdits.isEmpty)
    }
}
