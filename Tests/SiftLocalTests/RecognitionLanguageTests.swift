import SiftCore
import XCTest
@testable import SiftLocal

final class RecognitionLanguageTests: XCTestCase {
    func testSelectableLanguagesReachTheInstalledWhisperDecoder() throws {
        for value in LocalLanguage.allCases {
            if value == .auto || value == .mixed { continue }
            XCTAssertEqual(try LocalTranscriptionEngine.language(value.inferenceCode), value.rawValue)
        }
        XCTAssertEqual(try LocalTranscriptionEngine.language("ja-JP"), "ja")
        XCTAssertNil(try LocalTranscriptionEngine.language("auto"))
        XCTAssertThrowsError(try LocalTranscriptionEngine.language("unsupported"))
    }
}
