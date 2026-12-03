import XCTest
import SiftCore
import SiftCapture
@testable import SiftApp

@MainActor
final class TranscriptEditorGuardTests: XCTestCase {
    func testEditorBlocksNewRecordingBeforePermissionAndDefersSummaryConsent() async throws {
        let document = RecordingDocument(title: "Synthetic edit", segments: [.init(start: 0, end: 2, text: "Original")])
        let (model, store) = try workspace(for: document) { XCTFail("No upload before consent"); return nil }
        model.preferences.summaryExecution = .api
        model.transcriptEditorID = document.id
        await model.startRecording(title: "Blocked")
        XCTAssertEqual(try store.list().map(\.id), [document.id])
        XCTAssertNil(model.recordingID)
        XCTAssertFalse(model.startingRecording)
        model.generateConfiguredSummary(id: document.id)
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertEqual(model.summaryConsentQueue.waiting.count, 1)
        model.transcriptEditorID = nil
        model.offerQueuedSummaryConsent()
        XCTAssertEqual(model.pendingCloudID, document.id)
        XCTAssertTrue(model.showCloudConsent)
        model.dismissCloudConsent()
    }

    func testIntegrityFailureConsumesRequestAndExplicitRetryUsesNewPreset() async throws {
        let document = RecordingDocument(title: "Synthetic settings retry", segments: [.init(start: 0, end: 2, text: "Original")])
        let (model, store) = try workspace(for: document) { XCTFail("No upload before consent"); return nil }
        model.preferences.summaryExecution = .api
        model.preferences.cloud.summaryPresetID = "gpt-6-luna"
        var changed = model.preferences
        changed.cloud.summaryPresetID = "gpt-6.2-sol"
        try SiftPreferencesRepository(rootURL: store.rootURL).save(changed)
        model.generateConfiguredSummary(id: document.id)
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertTrue(model.summaryConsentQueue.waiting.isEmpty)
        XCTAssertEqual(model.preferences.cloud.summaryPresetID, "gpt-6.2-sol")
        model.generateConfiguredSummary(id: document.id)
        XCTAssertTrue(model.showCloudConsent)
        XCTAssertEqual(model.pendingCloudPresetID, "gpt-6.2-sol")
        model.dismissCloudConsent()
    }

    func testRepeatedManualRequestRefreshesQueuedSelection() async throws {
        let document = RecordingDocument(title: "Synthetic queued selection", segments: [.init(start: 0, end: 2, text: "Original")])
        let (model, _) = try workspace(for: document) { nil }
        model.preferences.summaryExecution = .api
        model.transcriptEditorID = document.id
        model.generateConfiguredSummary(id: document.id)
        model.preferences.cloud.summaryPresetID = "gpt-6.2-sol"
        model.generateConfiguredSummary(id: document.id)
        XCTAssertEqual(model.summaryConsentQueue.waiting.count, 1)
        model.transcriptEditorID = nil
        model.offerQueuedSummaryConsent()
        XCTAssertEqual(model.pendingCloudPresetID, "gpt-6.2-sol")
        model.dismissCloudConsent()
    }
}
