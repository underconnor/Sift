import Foundation
import XCTest
@testable import SiftCore

final class SummaryExecutionPreferencesTests: XCTestCase {
    func testExistingSettingsKeepLocalSummaryAndManualAPIChoiceAcrossRoundTrip() throws {
        let legacy = Data(#"{"cloud":{"summaryPresetID":"claude-sonnet-5-5"},"language":"ko"}"#.utf8)
        var preferences = try JSONDecoder().decode(SiftPreferences.self, from: legacy)
        XCTAssertEqual(preferences.summaryExecution, .onDevice)
        XCTAssertEqual(preferences.cloud.summaryPresetID, "claude-sonnet-5-5")
        preferences.summaryExecution = .api
        preferences.language = .ja
        let reloaded = try JSONDecoder().decode(SiftPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(reloaded.cloud.summaryPresetID, "claude-sonnet-5-5")
        XCTAssertEqual(reloaded.summaryExecution, .api)
        XCTAssertEqual(reloaded.language.inferenceCode, "ja")
        for model in LocalModelDescriptor.catalog { XCTAssertTrue(model.isMultilingual) }
    }
}
