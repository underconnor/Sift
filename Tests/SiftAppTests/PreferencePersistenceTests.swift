import Foundation
import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class PreferencePersistenceTests: XCTestCase {
    func testFailedSettingsSaveRestoresDisplayedMCPPolicyUntilRetrySucceeds() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try LibraryStore(rootURL: root)
        let file = root.appendingPathComponent("preferences.json")
        defer {
            try? files.setAttributes([.immutable: false], ofItemAtPath: file.path)
            try? files.removeItem(at: root)
        }

        let repository = try SiftPreferencesRepository(rootURL: root)
        var saved = SiftPreferences()
        saved.interfaceLanguage = .en
        saved.mcpEnabled = true
        try repository.save(saved)
        let workspace = WorkspaceModel(library: store)
        workspace.settingsActivated = true
        let server = MCPRequestHandler(store: store)

        // A locked file remains readable by the live server but can't be replaced.
        try files.setAttributes([.immutable: true], ofItemAtPath: file.path)
        var edited = saved
        edited.mcpEnabled = false
        edited.summaryModelID = "compact"
        edited.interfaceLanguage = .ko
        workspace.preferences = edited

        XCTAssertEqual(workspace.preferences, saved)
        XCTAssertEqual(try repository.load(), saved)
        XCTAssertFalse(try advertisedTools(server).isEmpty)
        XCTAssertTrue(try XCTUnwrap(workspace.errorMessage).contains("previous settings"))
        XCTAssertNil(workspace.settingsRefresh, "A rejected setting must not start model verification")

        try files.setAttributes([.immutable: false], ofItemAtPath: file.path)
        workspace.preferences.mcpEnabled = false
        XCTAssertFalse(workspace.preferences.mcpEnabled)
        XCTAssertFalse(try repository.load().mcpEnabled)
        XCTAssertTrue(try advertisedTools(server).isEmpty)
        XCTAssertNil(workspace.settingsRefresh)
    }

    private func advertisedTools(_ server: MCPRequestHandler) throws -> [[String: Any]] {
        let request = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        let response = try XCTUnwrap(server.handle(request))
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
        let result = try XCTUnwrap(message["result"] as? [String: Any])
        return try XCTUnwrap(result["tools"] as? [[String: Any]])
    }
}
