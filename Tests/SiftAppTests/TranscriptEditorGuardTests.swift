import XCTest
import SiftCore
import SiftCapture
@testable import SiftApp

@MainActor
final class TranscriptEditorGuardTests: XCTestCase {
    func testEditorBlocksNewRecordingBeforePermissionAndDefersSummary() async throws {
        let document = RecordingDocument(title: "Synthetic edit", segments: [.init(start: 0, end: 2, text: "Original")])
        let (model, store) = try workspace(for: document) { return nil }
        model.preferences.summaryExecution = .api
        model.transcriptEditorID = document.id
        await model.startRecording(title: "Blocked")
        XCTAssertEqual(try store.list().map(\.id), [document.id])
        XCTAssertNil(model.recordingID)
        XCTAssertFalse(model.startingRecording)
        model.generateConfiguredSummary(id: document.id)
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertEqual(model.summaryQueue.count, 1)
        XCTAssertEqual(model.summaryQueue.first?.presetID, model.preferences.cloud.summaryPresetID)
        model.transcriptEditorID = nil
        model.runQueuedSummaries()
        XCTAssertFalse(model.showCloudConsent)
        let task = try XCTUnwrap(model.cloudTasks[document.id])
        await task.value
    }

    func testIntegrityFailureConsumesRequestAndExplicitRetryUsesNewPreset() async throws {
        let document = RecordingDocument(title: "Synthetic settings retry", segments: [.init(start: 0, end: 2, text: "Original")])
        let (model, store) = try workspace(for: document) { return nil }
        model.preferences.summaryExecution = .api
        model.preferences.cloud.summaryPresetID = "gpt-6-luna"
        var changed = model.preferences
        changed.cloud.summaryPresetID = "gpt-6.2-sol"
        try SiftPreferencesRepository(rootURL: store.rootURL).save(changed)
        model.generateConfiguredSummary(id: document.id)
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertTrue(model.summaryQueue.isEmpty)
        XCTAssertEqual(model.preferences.cloud.summaryPresetID, "gpt-6.2-sol")
        model.generateConfiguredSummary(id: document.id)
        XCTAssertFalse(model.showCloudConsent)
        let task = try XCTUnwrap(model.cloudTasks[document.id])
        await task.value
    }

    func testRepeatedManualRequestRefreshesQueuedSelection() async throws {
        let document = RecordingDocument(title: "Synthetic queued selection", segments: [.init(start: 0, end: 2, text: "Original")])
        let (model, _) = try workspace(for: document) { nil }
        model.preferences.summaryExecution = .api
        model.transcriptEditorID = document.id
        model.generateConfiguredSummary(id: document.id)
        model.preferences.cloud.summaryPresetID = "gpt-6.2-sol"
        model.generateConfiguredSummary(id: document.id)
        XCTAssertEqual(model.summaryQueue.count, 1)
        XCTAssertEqual(model.summaryQueue.first?.presetID, model.preferences.cloud.summaryPresetID)
        model.transcriptEditorID = nil
        model.runQueuedSummaries()
        XCTAssertFalse(model.showCloudConsent)
        let task = try XCTUnwrap(model.cloudTasks[document.id])
        await task.value
    }
}
