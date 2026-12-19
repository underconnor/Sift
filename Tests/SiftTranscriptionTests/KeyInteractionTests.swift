import Security
import XCTest
@testable import SiftTranscription

final class KeyInteractionTests: XCTestCase {
    func testSilentKeychainScopeRestoresPriorPolicyEvenIfTheReadFails() throws {
        struct SyntheticFailure: Error {}
        func interactionAllowed() -> Bool {
            var flag = DarwinBoolean(true)
            XCTAssertEqual(SecKeychainGetUserInteractionAllowed(&flag), errSecSuccess)
            return flag.boolValue
        }
        let before = interactionAllowed()
        XCTAssertThrowsError(try SecureKeyStore.withoutPrompt {
            XCTAssertFalse(interactionAllowed())
            throw SyntheticFailure()
        })
        XCTAssertEqual(interactionAllowed(), before)
        XCTAssertFalse(try SecureKeyStore.withoutPrompt { interactionAllowed() })
        XCTAssertEqual(interactionAllowed(), before)
    }
}
