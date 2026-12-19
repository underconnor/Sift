import AppKit
import Carbon.HIToolbox
import XCTest
@testable import SiftApp

final class KeyboardFocusTests: XCTestCase {
    func testKoreanCompositionAndCaretMovementDoNotEnableRowOutlines() {
        for key in [kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter, kVK_LeftArrow, kVK_DownArrow, kVK_End] {
            XCTAssertFalse(KeyboardFocusRing.isNavigationKey(key, modifiers: [], editingText: true))
        }
        XCTAssertTrue(KeyboardFocusRing.isNavigationKey(kVK_Tab, modifiers: [], editingText: true))
        XCTAssertTrue(KeyboardFocusRing.isNavigationKey(kVK_Tab, modifiers: .shift, editingText: true))
    }

    func testKeyboardFocusRespectsInputSwitchingAndCommandShortcuts() {
        XCTAssertTrue(KeyboardFocusRing.isNavigationKey(kVK_Tab, modifiers: .shift))
        XCTAssertTrue(KeyboardFocusRing.isNavigationKey(kVK_DownArrow, modifiers: [.numericPad, .function]))
        XCTAssertTrue(KeyboardFocusRing.isNavigationKey(kVK_Space, modifiers: []))
        XCTAssertFalse(KeyboardFocusRing.isNavigationKey(kVK_Space, modifiers: .control))
        XCTAssertFalse(KeyboardFocusRing.isNavigationKey(kVK_Space, modifiers: .command))
        XCTAssertFalse(KeyboardFocusRing.isNavigationKey(kVK_UpArrow, modifiers: [.command, .function]))
        XCTAssertFalse(KeyboardFocusRing.isNavigationKey(kVK_RightArrow, modifiers: .option))
        XCTAssertFalse(KeyboardFocusRing.isNavigationKey(kVK_ANSI_K, modifiers: .command))
    }
}
