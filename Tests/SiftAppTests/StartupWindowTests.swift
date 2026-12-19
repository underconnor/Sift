import Foundation
import XCTest
@testable import SiftApp

final class StartupWindowTests: XCTestCase {
    func testDefaultSizeFitsTheVisibleScreen() {
        XCTAssertEqual(StartupWindow.defaultSize(for: CGSize(width: 1440, height: 900)), CGSize(width: 1000, height: 680))
        XCTAssertEqual(StartupWindow.defaultSize(for: CGSize(width: 900, height: 650)), CGSize(width: 868, height: 618))
    }

    func testLargeRestoredFrameShrinksOnceAndStaysOnItsDisplay() throws {
        let suite = "StartupWindowTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let screen = CGRect(x: -1440, y: 40, width: 1440, height: 900)
        let restored = CGRect(x: -1300, y: 120, width: 1380, height: 880)
        XCTAssertNil(StartupWindow.migratedFrame(screen, visibleFrame: screen, defaults: defaults, fullScreen: true))
        let compact = try XCTUnwrap(StartupWindow.migratedFrame(restored, visibleFrame: screen, defaults: defaults))
        XCTAssertEqual(compact, CGRect(x: -1300, y: 260, width: 1000, height: 680))
        XCTAssertNil(StartupWindow.migratedFrame(restored, visibleFrame: screen, defaults: defaults))
    }

    func testSmallRestoredWindowIsKeptAndMigrationIsConsumed() throws {
        let suite = "StartupWindowTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let small = CGRect(x: 60, y: 40, width: 760, height: 530)
        XCTAssertNil(StartupWindow.migratedFrame(small, visibleFrame: screen, defaults: defaults))
        XCTAssertNil(StartupWindow.migratedFrame(screen, visibleFrame: screen, defaults: defaults))
    }
}
