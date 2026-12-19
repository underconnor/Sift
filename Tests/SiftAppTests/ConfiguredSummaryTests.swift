import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class ConfiguredSummaryTests: XCTestCase {
    private func recording(_ name: String) -> RecordingDocument {
        RecordingDocument(title: name, segments: [.init(start: 0, end: 1, text: name, origin: .live)])
    }

    func testDisablingAutomaticTitlesBeforeDeliveryKeepsTheCurrentTitle() async throws {
        var doc = recording("Initial title")
        doc.titleEditedByUser = false
        let (model, store) = try workspace(for: doc) { "fake" }
        model.preferences.summaryExecution = .api
        model.preferences.autoTitle = true
        model.runAPISummary = { [unowned model] _, _, _ in
            model.preferences.autoTitle = false
            return ("Summary", "Suggested", [])
        }
        model.generateConfiguredSummary()
        let task = try XCTUnwrap(model.cloudTasks[doc.id])
        await task.value
        await model.cloudUsageRefreshTask?.value
        let saved = try store.load(id: doc.id)
        XCTAssertEqual(saved.title, doc.title)
        XCTAssertEqual(saved.summary, "Summary")
        XCTAssertEqual(saved.summaryRevisions.last?.generatedTitle, "Suggested")
    }

    func testSummaryPreservesPartialTranscriptWarningAndStatus() async throws {
        var doc = recording("Partial transcript")
        doc.status = .failed
        doc.lastError = "Partial capture"
        let (model, store) = try workspace(for: doc) { "fake" }
        model.preferences.summaryExecution = .api
        model.runAPISummary = { _, _, _ in ("Partial summary", nil, []) }
        model.generateConfiguredSummary()
        let task = try XCTUnwrap(model.cloudTasks[doc.id])
        await task.value
        await model.cloudUsageRefreshTask?.value
        let saved = try store.load(id: doc.id)
        XCTAssertEqual(saved.summary, "Partial summary")
        XCTAssertEqual(saved.status, .failed)
        XCTAssertEqual(saved.lastError, doc.lastError)
    }

    func testSummaryReportsChangedSettingsBeforeKeyRead() async throws {
        let doc = recording("Changed")
        let (model, _) = try workspace(for: doc) { XCTFail("Key read"); return nil }
        model.preferences.summaryExecution = .api
        model.generateConfiguredSummary()
        let task = try XCTUnwrap(model.cloudTasks[doc.id])
        model.preferences.summaryExecution = .onDevice
        await task.value
        await model.cloudUsageRefreshTask?.value
        XCTAssertNotNil(model.errorMessage)
    }

    func testManualSummaryStartsImmediatelyOnceWithoutSheetAndProtectsDraft() async throws {
        let first = recording("First"), other = recording("Other")
        let (model, store) = try workspace(for: first, additional: [other]) { "fake" }
        model.preferences.summaryExecution = .api
        model.preferences.autoTitle = true
        var calls = 0
        model.runAPISummary = { _, job, _ in
            calls += 1
            XCTAssertEqual(job.document.id, first.id)
            XCTAssertEqual(job.preset.id, "gpt-6-luna")
            XCTAssertEqual(job.style, .detailed)
            XCTAssertTrue(job.context.isEmpty)
            DocumentTextWriter.shared.update(\.title, to: "직접 지은 제목", id: first.id, model: model)
            return ("핵심 정리", "제안된 제목", [])
        }
        model.generateConfiguredSummary(id: first.id, style: .detailed)
        model.generateConfiguredSummary(id: first.id, style: .concise)
        XCTAssertFalse(model.showCloudConsent)
        let task = try XCTUnwrap(model.cloudTasks[first.id])
        model.selection = other.id
        model.tab = .notes
        await task.value
        await model.cloudUsageRefreshTask?.value
        let saved = try store.load(id: first.id)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(saved.title, "직접 지은 제목")
        XCTAssertTrue(saved.titleEditedByUser)
        XCTAssertEqual(saved.summary, "핵심 정리")
        XCTAssertEqual(saved.summaryRevisions.last?.style, .detailed)
        XCTAssertEqual(model.tab, .notes)
        XCTAssertEqual(try store.load(id: other.id), other)
    }

    func testStopStartsOneAutomaticSummaryWithoutConsentOrNavigation() async throws {
        let first = recording("Read"), second = recording("Stopped")
        let (model, store) = try workspace(for: first, additional: [second]) { "fake" }
        model.preferences.summaryExecution = .api
        model.preferences.autoSummary = true
        model.preferences.diarizationEnabled = false
        model.runAPISummary = { _, job, _ in
            XCTAssertEqual(job.document.id, second.id)
            XCTAssertEqual(job.style, .standard)
            XCTAssertTrue(job.context.isEmpty)
            return ("저장된 요약", nil, [])
        }
        model.finishLocalProcessing(id: second.id, preferences: model.preferences)
        await model.localTasks[second.id]?.value
        await model.cloudTasks[second.id]?.value
        await model.cloudUsageRefreshTask?.value
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertEqual(model.selection, first.id)
        XCTAssertEqual(try store.load(id: second.id).summaryRevisions.count, 1)
        XCTAssertTrue(try store.load(id: first.id).summary.isEmpty)
    }

    func testDisabledOrChangedDestinationCancelsQueuedAutoSummaryAndZeroCapBlocksKeyRead() async throws {
        let doc = recording("No upload")
        let (model, _) = try workspace(for: doc) { XCTFail("Key access"); return nil }
        model.preferences.summaryExecution = .api
        model.preferences.autoSummary = true
        model.preferences.diarizationEnabled = false
        let snapshot = model.preferences
        model.preferences.cloud.summaryPresetID = "gpt-6.2-sol"
        model.finishLocalProcessing(id: doc.id, preferences: snapshot)
        await model.localTasks[doc.id]?.value
        XCTAssertTrue(model.cloudTasks.isEmpty)
        model.preferences.cloud.monthlyCallLimit = 0
        model.generateConfiguredSummary()
        await model.cloudTasks[doc.id]?.value
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertNotNil(model.errorMessage)
    }

    func testReplacingOrDeletingTheCredentialInvalidatesPreviousModelAvailability() async throws {
        var key = "first-fixture"
        let (model, _) = try workspace(for: recording("Test")) { key }
        let listing = ProviderModelListing { _, key in
            [try XCTUnwrap(CloudCatalog.preset(id: key == "first-fixture" ? "gpt-6-luna" : "gpt-6.2-sol"))]
        }
        await listing.refresh(.openAI, model: model).value
        guard case .loaded(let initial) = listing.status[.openAI] else { return XCTFail("Expected initial models") }
        XCTAssertEqual(initial.map(\.id), ["gpt-6-luna"])
        key = "second-fixture"
        let refreshed = listing.refresh(.openAI, model: model)
        guard case .loading = listing.status[.openAI] else { return XCTFail("Old models still displayed") }
        await refreshed.value
        guard case .loaded(let replacement) = listing.status[.openAI] else { return XCTFail("Expected replacement models") }
        XCTAssertEqual(replacement.map(\.id), ["gpt-6.2-sol"])
        listing.clear(.openAI)
        XCTAssertNil(listing.status[.openAI])
    }
}
