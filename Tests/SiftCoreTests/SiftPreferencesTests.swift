import Foundation
import XCTest
@testable import SiftCore

final class SiftPreferencesTests: XCTestCase {
    private var library: URL!
    private var repository: SiftPreferencesRepository!

    override func setUpWithError() throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        repository = try SiftPreferencesRepository(rootURL: library)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: library.path) { try FileManager.default.removeItem(at: library) }
    }

    func testFirstReadUsesLocalDefaultsAndLegacySeedWithoutCreatingAFile() throws {
        let fresh = try repository.loadWithStatus()
        XCTAssertEqual(fresh.status, .missing)
        XCTAssertEqual(fresh.preferences.engine, .whisperKit)
        XCTAssertEqual(fresh.preferences.language, .ko)
        XCTAssertEqual(fresh.preferences.quality, .balanced)
        XCTAssertEqual(fresh.preferences.modelSelection, .automatic)
        XCTAssertEqual(fresh.preferences.captureSource, .microphone)
        XCTAssertTrue(fresh.preferences.autoTitle)
        XCTAssertTrue(fresh.preferences.diarizationEnabled)
        XCTAssertEqual(fresh.preferences.summaryModelID, "automatic")
        XCTAssertFalse(fresh.preferences.shouldSummarizeAfterStop)
        var seed = SiftPreferences()
        seed.language = .en
        XCTAssertEqual(try repository.load(defaults: seed).language, .en)
        XCTAssertEqual(repository.modelsDirectoryURL.lastPathComponent, "Models")
        XCTAssertEqual(repository.modelsDirectoryURL.deletingLastPathComponent().resolvingSymlinksInPath().path,
                       library.resolvingSymlinksInPath().path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.path))
    }

    func testRelaunchRestoresManualModelLanguageSourceAndSummaryChoices() throws {
        var preferences = SiftPreferences()
        preferences.modelSelection = .manual(id: "openai_whisper-small")
        preferences.language = .mixed
        preferences.quality = .quality
        preferences.captureSource = .mixed
        preferences.autoSummary = true
        preferences.summaryAfterStop = true
        preferences.autoTitle = false
        preferences.summaryModelID = "compact"
        preferences.diarizationEnabled = false
        try repository.save(preferences)
        let reopened = try SiftPreferencesRepository(rootURL: library)
        let saved = try reopened.loadWithStatus()
        XCTAssertEqual(saved.status, .saved)
        XCTAssertEqual(saved.preferences, preferences)
        XCTAssertEqual(saved.preferences.language.inferenceCode, "auto")
        XCTAssertTrue(saved.preferences.shouldSummarizeAfterStop)
        preferences.summaryAfterStop = false
        XCTAssertFalse(preferences.shouldSummarizeAfterStop)
        preferences.captureSource = .imported
        XCTAssertThrowsError(try reopened.save(preferences))
        XCTAssertEqual(try reopened.load(), saved.preferences)
    }

    func testCorruptAndNewerSettingsRemainIntactWhenRead() throws {
        try repository.save(SiftPreferences())
        let file = library.appendingPathComponent("preferences.json")
        var seed = SiftPreferences()
        seed.language = .en
        for invalid in ["bad-json", #"{"version":1,"preferences":{"language":"unsupported"}}"#] {
            let bytes = Data(invalid.utf8)
            try bytes.write(to: file)
            let result = try repository.loadWithStatus(defaults: seed)
            XCTAssertEqual(result.status, .malformed)
            XCTAssertEqual(result.preferences, seed)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
        let future = Data(#"{"version":99,"futureSetting":"preserve"}"#.utf8)
        try future.write(to: file)
        XCTAssertEqual(try repository.loadWithStatus().status, .newerVersion)
        XCTAssertThrowsError(try repository.save(seed))
        XCTAssertEqual(try Data(contentsOf: file), future)
    }

    func testPartialSettingsUseDefaultsAndRetainKnownFields() throws {
        try repository.save(SiftPreferences())
        let file = library.appendingPathComponent("preferences.json")
        try Data(#"{"version":1,"preferences":{"language":"en","autoSummary":true}}"#.utf8).write(to: file)
        let result = try repository.loadWithStatus()
        XCTAssertEqual(result.status, .saved)
        XCTAssertEqual(result.preferences.language, .en)
        XCTAssertTrue(result.preferences.shouldSummarizeAfterStop)
        XCTAssertTrue(result.preferences.autoTitle)
    }

    func testRecommendationUsesArchitectureMemoryAndQualityWhileManualChoiceSurvivesHardwareChange() throws {
        let catalog = LocalModelDescriptor.catalog
        let modest = HardwareProfile(architecture: .appleSilicon, memoryGiB: 8)
        let pro = HardwareProfile(architecture: .appleSilicon, memoryGiB: 48)
        var p = SiftPreferences()
        XCTAssertEqual(p.recommendedModel(in: catalog, hardware: pro)?.id, "openai_whisper-large-v3-v20240930_626MB")
        XCTAssertEqual(p.recommendedModel(in: catalog, hardware: modest)?.id, "openai_whisper-small")
        XCTAssertEqual(p.recommendedModel(in: catalog, hardware: .init(architecture: .intel, memoryGiB: 48))?.id, "openai_whisper-small")
        p.quality = .fast
        XCTAssertEqual(p.selectedModel(in: catalog, hardware: modest)?.id, "openai_whisper-base")
        p.quality = .quality
        XCTAssertEqual(p.selectedModel(in: catalog, hardware: .init(architecture: .appleSilicon, memoryGiB: 16))?.family, .largeV3Turbo)
        p.modelSelection = .manual(id: "openai_whisper-tiny")
        XCTAssertEqual(p.selectedModel(in: catalog, hardware: pro)?.family, .tiny)
        p.modelSelection = .manual(id: "no-longer-offered")
        XCTAssertNil(p.selectedModel(in: catalog, hardware: pro))
        XCTAssertEqual(p.modelSelection, .manual(id: "no-longer-offered"))
        XCTAssertGreaterThan(HardwareProfile.current.memoryGiB, 0)
    }

    func testAutomaticAndManualSelectionRespectMultilingualRequirements() {
        let english = LocalModelDescriptor(id: "fixture-english", displayName: "English only", family: .small, isMultilingual: false)
        let multilingual = LocalModelDescriptor(id: "fixture-base", displayName: "Multilingual", family: .base)
        let machine = HardwareProfile(architecture: .appleSilicon, memoryGiB: 8)
        var prefs = SiftPreferences()
        for language: LocalLanguage in [.ko, .auto, .mixed] {
            prefs.language = language
            prefs.modelSelection = .automatic
            XCTAssertEqual(prefs.selectedModel(in: [english, multilingual], hardware: machine)?.id, multilingual.id)
            prefs.modelSelection = .manual(id: english.id)
            XCTAssertNil(prefs.selectedModel(in: [english, multilingual], hardware: machine))
        }
        prefs.language = .en
        XCTAssertEqual(prefs.selectedModel(in: [english], hardware: machine)?.id, english.id)
    }
}
