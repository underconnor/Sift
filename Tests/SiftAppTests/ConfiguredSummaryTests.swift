import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class ConfiguredSummaryTests: XCTestCase {
    private func recording(_ name: String) -> RecordingDocument {
        RecordingDocument(title: name, segments: [.init(start: 0, end: 1, text: name, origin: .live)])
    }

    func testAPIRequestUsesConfiguredPresetAndExplicitDocumentWithoutAccessingKey() async throws {
        let first = recording("First"), other = recording("Other")
        let (model, store) = try workspace(for: first, additional: [other]) { XCTFail("Unapproved transfer"); return nil }
        let localModel = model.selectedLocalModel?.id
        model.preferences.summaryExecution = .api
        model.preferences.cloud.summaryPresetID = "gpt-6-luna"
        model.selection = other.id
        model.generateConfiguredSummary(id: first.id)
        XCTAssertTrue(model.showCloudConsent)
        XCTAssertEqual(model.pendingCloudDocument?.id, first.id)
        XCTAssertEqual(model.pendingCloudPresetID, "gpt-6-luna")
        XCTAssertEqual(model.pendingCloudAction, .summarize)
        XCTAssertTrue(model.cloudTasks.isEmpty)
        XCTAssertEqual(model.selectedLocalModel?.id, localModel)
        model.dismissCloudConsent()
        XCTAssertEqual(try store.load(id: first.id), first)
    }

    func testAfterStopQueuesCorrectDocumentBehindVisibleConsentWithoutUploading() async throws {
        let first = recording("Review A"), second = recording("Stop B")
        let (model, store) = try workspace(for: first, additional: [second]) { XCTFail("Unapproved transfer"); return nil }
        model.preferences.summaryExecution = .api
        model.preferences.autoSummary = true
        model.preferences.diarizationEnabled = false
        model.requestCloud(.summarize)
        model.finishLocalProcessing(id: second.id, preferences: model.preferences)
        await model.localTasks[second.id]?.value
        XCTAssertEqual(model.pendingCloudDocument?.id, first.id)
        model.dismissCloudConsent()
        model.presentNextSummaryConsent()
        XCTAssertTrue(model.showCloudConsent)
        XCTAssertEqual(model.pendingCloudDocument?.id, second.id)
        XCTAssertEqual(model.pendingCloudPresetID, "gpt-6-luna")
        XCTAssertTrue(model.cloudTasks.isEmpty)
        XCTAssertEqual(try store.load(id: second.id), second)
        model.dismissCloudConsent()
        model.presentNextSummaryConsent()
        XCTAssertFalse(model.showCloudConsent)
    }

    func testWaitingSummarySurvivesPendingSaveAndOtherReadyRequestCanProceed() async throws {
        let first = recording("First"), waiting = recording("Waiting"), ready = recording("Ready")
        let (model, _) = try workspace(for: first, additional: [waiting, ready]) { XCTFail("Unapproved transfer"); return nil }
        model.preferences.summaryExecution = .api
        model.generateConfiguredSummary(id: first.id)
        model.generateConfiguredSummary(id: waiting.id)
        model.generateConfiguredSummary(id: ready.id)
        model.pendingCloudSaves[waiting.id] = .transcript(presetID: "nova-3", segments: [], contextual: [], warnings: [], partial: true)
        model.dismissCloudConsent()
        model.presentNextSummaryConsent()
        XCTAssertEqual(model.pendingCloudDocument?.id, ready.id)
        model.dismissCloudConsent()
        model.presentNextSummaryConsent()
        XCTAssertFalse(model.showCloudConsent)
        model.discardCloudResult(id: waiting.id)
        XCTAssertEqual(model.pendingCloudDocument?.id, waiting.id)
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
