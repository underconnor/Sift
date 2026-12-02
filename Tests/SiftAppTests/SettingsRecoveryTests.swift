import Foundation
import XCTest
import SiftCore
import SiftSpeakers
@testable import SiftApp

@MainActor
final class SettingsRecoveryTests: XCTestCase {
    private func fixture(settings: Data?) throws -> (WorkspaceModel, LibraryStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try LibraryStore(rootURL: directory)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let doc = RecordingDocument(title: "Fixture", segments: [.init(start: 0, end: 2, text: "Saved words")])
        try store.save(doc)
        let file = directory.appendingPathComponent("preferences.json")
        if let settings { try settings.write(to: file) }
        let model = WorkspaceModel(library: store, providerKeyLoader: { _ in XCTFail("Paid task reached credential lookup"); return nil })
        model.selection = doc.id
        return (model, store, file)
    }

    func testMalformedAndFutureSettingsPreservedOnUnrelatedEditAndCloudRequest() throws {
        for data in [Data("damaged".utf8), Data(#"{"version":10,"unknown":true}"#.utf8)] {
            let (model, store, file) = try fixture(settings: data)
            model.preferences.interfaceLanguage = .en
            XCTAssertEqual(try Data(contentsOf: file), data)
            XCTAssertFalse(model.preferences.mcpEnabled)
            XCTAssertFalse(model.preferences.mcpAllowAudio)
            XCTAssertEqual(model.preferences.cloud.monthlyBudgetUSD, 0)
            XCTAssertTrue(model.preferences.cloud.stopAtBudget)
            model.requestCloud(.summarize)
            XCTAssertFalse(model.showCloudConsent)
            XCTAssertNil(model.launchCloudAction())
            XCTAssertThrowsError(try SiftPreferencesRepository(rootURL: store.rootURL).save(SiftPreferences()))
            XCTAssertEqual(try Data(contentsOf: file), data)
        }
    }

    func testSettingsDamagedAfterConsentPreventSubmission() async throws {
        let (model, _, file) = try fixture(settings: nil)
        model.requestCloud(.summarize)
        XCTAssertTrue(model.showCloudConsent)
        await model.cloudUsageRefreshTask?.value
        try Data("broken".utf8).write(to: file, options: .atomic)
        let action = model.launchCloudAction()
        XCTAssertNil(action)
        await action?.value
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertFalse(model.preferences.mcpEnabled)
    }

    func testExplicitRecoveryBacksUpExactBytesAndRetriesAfterFailedReplacement() throws {
        let malformed = Data([0xff, 0x00, 0x0a, 0x7b])
        let (model, store, file) = try fixture(settings: malformed)
        let repository = try SiftPreferencesRepository(rootURL: store.rootURL)
        let doc = try XCTUnwrap(model.selectedDocument)
        XCTAssertEqual(model.preferenceLoadStatus, .malformed)
        XCTAssertNotNil(model.settingsIntegrityMessage)
        let files = FileManager.default
        try files.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? files.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        model.recoverMalformedSettings()
        XCTAssertEqual(model.preferenceLoadStatus, .malformed)
        XCTAssertEqual(try Data(contentsOf: file), malformed)
        model.requestCloud(.summarize)
        XCTAssertFalse(model.showCloudConsent)

        try files.setAttributes([.immutable: false], ofItemAtPath: file.path)
        model.recoverMalformedSettings()
        let backups = try files.contentsOfDirectory(at: store.rootURL, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("preferences-backup-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), malformed)
        XCTAssertEqual(model.preferenceLoadStatus, .saved)
        XCTAssertNil(model.settingsIntegrityMessage)
        XCTAssertEqual(try repository.load(), SiftPreferences.recoveryDefaults)
        XCTAssertEqual(model.preferences, SiftPreferences.recoveryDefaults)
        XCTAssertEqual(try store.load(id: doc.id), doc)
        model.preferences.interfaceLanguage = .en
        XCTAssertEqual(try repository.load().interfaceLanguage, .en)
        XCTAssertThrowsError(try repository.recoverMalformed())
    }

    func testStaleRecoveryConfirmationCannotReplaceNewerFile() throws {
        let (model, store, file) = try fixture(settings: Data("damaged".utf8))
        let newer = Data(#"{"version":99,"keep":"newer format"}"#.utf8)
        try newer.write(to: file, options: .atomic)
        model.recoverMalformedSettings()
        XCTAssertEqual(model.preferenceLoadStatus, .newerVersion)
        XCTAssertNotNil(model.settingsIntegrityMessage)
        XCTAssertFalse(model.preferences.mcpEnabled)
        model.requestCloud(.transcribe)
        XCTAssertFalse(model.showCloudConsent)
        XCTAssertEqual(try Data(contentsOf: file), newer)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.rootURL.path)
        XCTAssertFalse(files.contains { $0.hasPrefix("preferences-backup-") })
    }

    func testUnavailableSpeakerAnalysisRecordsWarningForSavedTranscript() async throws {
        let (model, store, _) = try fixture(settings: nil)
        let doc = try XCTUnwrap(model.selectedDocument)
        var options = model.preferences
        options.diarizationEnabled = false
        model.finishLocalProcessing(id: doc.id, preferences: options)
        await model.localTasks[doc.id]?.value
        XCTAssertTrue(try store.load(id: doc.id).transcriptionWarnings.isEmpty)
        options.diarizationEnabled = true
        model.finishLocalProcessing(id: doc.id, preferences: options)
        await model.localTasks[doc.id]?.value
        let updated = try store.load(id: doc.id)
        XCTAssertEqual(updated.segments, doc.segments)
        let reason = LocalSpeakerService.isSupported ? LocalSpeakerError.modelMissing : .unsupported
        XCTAssertTrue(updated.transcriptionWarnings.contains(reason.localizedDescription))
    }
}
