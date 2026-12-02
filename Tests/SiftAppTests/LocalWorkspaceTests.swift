import Foundation
import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class LocalWorkspaceTests: XCTestCase {
    func testFirstLaunchMigratesShippedMixedLanguageAndKeepsAnOldCloudChoiceOutOfLocalRecording() async throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: library) }

        // The argument domain exists only in this test process. Restoration is synchronous
        // on the main actor before other workspace initializers can observe the overrides.
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var overrides = arguments
        overrides["transcriptionModel"] = "gpt-4o-transcribe-diarize"
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        let oldLibrary = ProcessInfo.processInfo.environment["SIFT_LIBRARY_PATH"]
        XCTAssertEqual(setenv("SIFT_LIBRARY_PATH", library.path, 1), 0)
        defer {
            if let oldLibrary { setenv("SIFT_LIBRARY_PATH", oldLibrary, 1) }
            else { unsetenv("SIFT_LIBRARY_PATH") }
        }

        for setting in ["en,ko", "ko,en"] {
            overrides["recordingLanguage"] = setting
            defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
            let model = WorkspaceModel(apiKeyLoader: { XCTFail("Local settings accessed the cloud key"); return nil })
            XCTAssertEqual(model.store?.rootURL.resolvingSymlinksInPath().path, library.resolvingSymlinksInPath().path)
            XCTAssertEqual(model.preferences.language, .mixed, setting)
            XCTAssertEqual(model.preferences.modelSelection, .automatic)
            XCTAssertEqual(model.preferences.engine, .whisperKit)
            XCTAssertEqual(model.selectedLocalModel?.id, model.recommendedLocalModel?.id)
            XCTAssertNotNil(model.selectedLocalModel)
            XCTAssertTrue(LocalModelDescriptor.catalog.contains { $0.id == model.selectedLocalModel?.id })
            XCTAssertFalse(model.showCloudConsent)
        }
    }

    func testSettingsChangesFromWorkspaceSurviveRelaunchWithoutDownloading() async throws {
        let (model, store) = try workspace(for: RecordingDocument(title: "Fixture"))
        model.activateLocalModels()
        model.preferences.modelSelection = .manual(id: "openai_whisper-tiny")
        model.preferences.language = .en
        model.preferences.captureSource = .mixed
        model.preferences.autoSummary = true
        model.preferences.summaryAfterStop = false
        model.preferences.summaryModelID = "compact"
        model.preferences.diarizationEnabled = false
        await model.settingsRefresh?.value
        let reopened = WorkspaceModel(library: store)
        XCTAssertEqual(reopened.preferences, model.preferences)
        XCTAssertEqual(reopened.selectedLocalModel?.id, "openai_whisper-tiny")
        XCTAssertFalse(reopened.preferences.shouldSummarizeAfterStop)
        XCTAssertFalse(model.localModelInstalled)
        XCTAssertNil(model.localDownloadProgress)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.rootURL.appendingPathComponent("Models").path))
    }

    func testAfterStopSkipsSummaryWhenEitherSettingIsOffAndOnlyAttemptsItWhenBothAreOn() async throws {
        let doc = RecordingDocument(title: "Meeting", segments: [.init(start: 0, end: 1, text: "A short meeting")],
                                    summary: "Existing summary")
        let (model, store) = try workspace(for: doc, apiKeyLoader: { XCTFail("Postprocessing requested a cloud key"); return nil })
        var frozen = SiftPreferences()
        frozen.diarizationEnabled = false
        for (automatic, afterStop) in [(false, true), (true, false), (true, true)] {
            model.errorMessage = nil
            frozen.autoSummary = automatic
            frozen.summaryAfterStop = afterStop
            model.finishLocalProcessing(id: doc.id, preferences: frozen)
            await model.localTasks[doc.id]?.value
            // The fixture has no installed summary model: only an attempted generation reports an error.
            XCTAssertEqual(model.errorMessage != nil, automatic && afterStop)
            XCTAssertEqual(try store.load(id: doc.id), doc)
            XCTAssertTrue(model.busyRecordings.isEmpty)
            XCTAssertFalse(model.showCloudConsent)
        }
    }

    func testLiveTextAndStopResultStayWithRecordingAfterNavigatingToAnotherDocument() async throws {
        let recorded = RecordingDocument(title: "Recording", status: .recording)
        let other = RecordingDocument(title: "Reading", summary: "Other summary", notes: "Other notes")
        let (model, store) = try workspace(for: recorded, additional: [other])
        let provisional = TranscriptSegment(start: 1, end: 2, text: "임시 자막", isFinal: false, origin: .live)
        var confirmed = provisional
        confirmed.text = "확정 자막"
        confirmed.isFinal = true
        model.recordingID = recorded.id
        model.lastRecordedID = recorded.id
        XCTAssertTrue(model.patch(id: recorded.id, persist: false) { $0.segments = [provisional] })
        model.selection = other.id
        XCTAssertEqual(model.liveSegments, [provisional])
        XCTAssertEqual(model.selectedDocument, other)
        XCTAssertTrue(model.finishRecording(assets: [], duration: 2, segments: [confirmed], failure: nil))
        XCTAssertNil(model.recordingID)
        XCTAssertEqual(model.liveSegments, [confirmed])
        XCTAssertEqual(model.selectedDocument, other)
        XCTAssertEqual(try store.load(id: other.id), other)
        let reopened = WorkspaceModel(library: store)
        reopened.selection = recorded.id
        XCTAssertEqual(reopened.selectedDocument?.displaySegments, [confirmed])
    }

    func testManualTitleAndNotesSurviveSummaryCommitAndTranscriptEditMakesOnlyThatSummaryStale() async throws {
        let row = TranscriptSegment(start: 0, end: 1, text: "Original wording")
        let doc = RecordingDocument(title: "Default title", segments: [row], titleEditedByUser: false)
        let other = RecordingDocument(title: "Other", summary: "Unaffected")
        let (model, store) = try workspace(for: doc, additional: [other])
        let fingerprint = WorkspaceModel.transcriptFingerprint(doc)
        let revision = SummaryRevision(modelID: "local-fixture", transcriptFingerprint: fingerprint, content: "Meeting summary", generatedTitle: "Suggested title")
        let writer = DocumentTextWriter()
        writer.update(\.title, to: "내 제목", id: doc.id, model: model)
        writer.update(\.notes, to: "내 메모", id: doc.id, model: model)
        model.selection = other.id
        XCTAssertTrue(writer.flushAll(model: model))
        XCTAssertTrue(model.patch(id: doc.id) { $0.applySummary(revision, replaceTitle: true) })
        XCTAssertEqual(model.selectedDocument, other)
        let saved = try store.load(id: doc.id)
        XCTAssertEqual(saved.title, "내 제목")
        XCTAssertEqual(saved.notes, "내 메모")
        XCTAssertEqual(saved.summary, "Meeting summary")
        XCTAssertEqual(saved.summaryRevisions, [revision])
        XCTAssertFalse(model.summaryIsOutdated(saved))
        XCTAssertTrue(model.patch(id: doc.id) { recording in
            do { try recording.editSegment(id: row.id, text: "Corrected wording") }
            catch { XCTFail("Could not edit persisted segment: \(error)") }
        })
        let reopened = WorkspaceModel(library: store)
        reopened.selection = doc.id
        let edited = try XCTUnwrap(reopened.selectedDocument)
        XCTAssertTrue(reopened.summaryIsOutdated(edited))
        XCTAssertEqual(edited.summaryRevisions, [revision])
        XCTAssertEqual(edited.notes, "내 메모")
        XCTAssertEqual(try store.load(id: other.id), other)
    }

    func testLatePCMFromPreviousRecordingCannotPublishOrSetWarningOnNewSession() async throws {
        let (model, _) = try workspace(for: RecordingDocument(title: "Local speech fixture"))
        let controller = try XCTUnwrap(model.localAI)
        let oldInput = controller.begin(id: UUID(), modelID: nil, language: "ko") { _ in
            XCTFail("A closed session published captions")
        }
        _ = controller.begin(id: UUID(), modelID: nil, language: "en") { _ in
            XCTFail("Stale input published to the next session")
        }
        await Task.detached {
            oldInput(.init(samples: [0, 0, 0], start: 0, source: .microphone))
        }.value
        let newRecording = await controller.finish()
        XCTAssertNil(newRecording.warning)
        XCTAssertTrue(newRecording.segments.isEmpty)

        let currentInput = controller.begin(id: UUID(), modelID: nil, language: "en") { _ in
            XCTFail("Missing model published a transcript")
        }
        await Task.detached {
            currentInput(.init(samples: [0, 0, 0], start: 0, source: .microphone))
        }.value
        let activeRecording = await controller.finish()
        XCTAssertNotNil(activeRecording.warning)
    }
}
