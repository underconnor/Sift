import AppKit
import SwiftUI
import XCTest
import SiftCore
@testable import SiftApp
@testable import SiftCapture

@MainActor
final class ReaderNativeFixtureTests: XCTestCase {
    func testSimulatedActiveReaderWindow() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["SIFT_READER_UI_QA"] == "1" else {
            throw XCTSkip("Set SIFT_READER_UI_QA=1 to open the synthetic reader window.")
        }
        let seconds = min(180, max(120, Int(environment["SIFT_READER_UI_QA_SECONDS"] ?? "") ?? 150))
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("SiftReaderQA-\(UUID())", isDirectory: true)
        let store = try LibraryStore(rootURL: root)
        defer { try? manager.removeItem(at: root) }
        var preferences = SiftPreferences()
        preferences.interfaceLanguage = .en
        try SiftPreferencesRepository(rootURL: root).save(preferences)

        let initialCount = 180
        let fragments = (1...initialCount).map { fragment($0, isFinal: $0 < initialCount) }
        let document = RecordingDocument(title: "Synthetic live reader", duration: Double(initialCount * 2),
                                         status: .recording, language: "en", segments: fragments)
        try store.save(document)
        let capture = CaptureController(microphoneAccess: { throw CaptureFailure("Synthetic input only") })
        let model = WorkspaceModel(library: store, capture: capture, apiKeyLoader: { nil }, providerKeyLoader: { _ in nil })
        model.selection = document.id
        model.recordingID = document.id
        XCTAssertEqual(model.liveSegments.count, initialCount)
        XCTAssertFalse(capture.isRecording)

        let suite = "SiftReaderQA.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = NSApplication.shared
        let policy = app.activationPolicy()
        app.setActivationPolicy(.regular)
        defer { app.setActivationPolicy(policy) }
        if !app.isRunning { app.finishLaunching() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Sift Reader QA — Synthetic Recording"
        window.contentView = NSHostingView(rootView: WorkspaceView()
            .environmentObject(model).defaultAppStorage(defaults)
            .siftInterfaceLanguage(.en).tint(.siftAccent))
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate()
        defer {
            window.close()
            window.contentView = nil
            model.recordingID = nil
            model.selection = nil
            model.documents.removeAll()
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds))
        var nextCaption = clock.now.advanced(by: .seconds(4))
        var number = initialCount
        while clock.now < deadline && window.isVisible && model.recordingID == document.id {
            // Command-line XCTest doesn't own NSApplication.run()'s event-dispatch loop.
            while let event = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
            if clock.now >= nextCaption, let index = model.documents.firstIndex(where: { $0.id == document.id }) {
                number += 1
                var updated = model.documents[index]
                updated.segments[updated.segments.count - 1].isFinal = true
                updated.segments.append(fragment(number, isFinal: false))
                updated.duration = Double(number * 2)
                model.documents[index] = updated
                nextCaption = clock.now.advanced(by: .seconds(4))
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertFalse(capture.isRecording)
        XCTAssertTrue(capture.retainedAssets.isEmpty)
    }

    private func fragment(_ number: Int, isFinal: Bool) -> TranscriptSegment {
        let start = Double((number - 1) * 2)
        let speaker = ((number - 1) / 18) % 2 + 1
        return TranscriptSegment(start: start, end: start + 2, speakerID: "local-\(speaker)",
                                 text: "Synthetic caption \(number) follows the sample discussion.",
                                 isFinal: isFinal, origin: .live)
    }
}
