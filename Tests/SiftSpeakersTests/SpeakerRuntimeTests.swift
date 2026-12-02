import Foundation
import SiftCore
import XCTest
@testable import SiftSpeakers

final class SpeakerRuntimeTests: XCTestCase {
    func testCancelledInferenceKillsRunningHelper() async throws {
        let location = try helper(script: """
        #!/bin/sh
        echo $$ > "${0%/*}/started"
        exec /bin/sleep 60
        """)
        defer { try? FileManager.default.removeItem(at: location.directory) }
        let task = Task {
            try await SpeakerHelperProcess.run(executable: location.executable, model: location.directory, audio: location.directory)
        }
        defer { task.cancel() }
        let marker = location.directory.appendingPathComponent("started")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: marker.path), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pidText = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(Int32(pidText))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testHelperCrashDoesNotCrashCaller() async throws {
        let location = try helper(script: "#!/bin/sh\nkill -KILL $$\n")
        defer { try? FileManager.default.removeItem(at: location.directory) }
        do {
            _ = try await SpeakerHelperProcess.run(executable: location.executable, model: location.directory, audio: location.directory)
            XCTFail("Expected recoverable helper failure")
        } catch {
            XCTAssertEqual(error as? LocalSpeakerError, .inferenceFailed)
        }
    }

    func testPinnedModelAndPublicTwoSpeakerSample() async throws {
        let env = ProcessInfo.processInfo.environment
        guard LocalSpeakerService.isSupported, let folder = env["SIFT_SPEAKER_QA_DIR"], let binary = env["SIFT_SPEAKER_QA_HELPER"] else {
            throw XCTSkip("Set the public sample and helper paths to run local inference.")
        }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        let model = directory.appendingPathComponent("installed", isDirectory: true)
        let service = LocalSpeakerService(modelDirectory: model, helperURL: URL(fileURLWithPath: binary))
        if env["SIFT_SPEAKER_QA_DOWNLOAD"] == "1" {
            try await service.install()
        }
        XCTAssertTrue(service.isInstalled)
        let intervals = try await service.diarize(audioURL: directory.appendingPathComponent("fixture/sample.wav"))
        XCTAssertEqual(Set(intervals.map(\.speaker)), [1, 2])
        XCTAssertTrue(intervals.allSatisfy { $0.start >= 0 && $0.end <= 30 })
        // Isolated single-speaker regions from pyannote's sample.rttm; final
        // reference interval deliberately contains two simultaneously speaking people.
        let segments = [(11.1, 14.0), (15, 17.5), (19.0, 21.0), (22.0, 26.5), (28.0, 28.4)].map {
            TranscriptSegment(start: $0.0, end: $0.1, text: "테스트")
        }
        let labels = SpeakerTimeline.attributing(segments, intervals: intervals).map(\.speakerName)
        XCTAssertEqual(labels, ["화자 1", "화자 2", "화자 1", "화자 2", nil])
    }

    private func helper(script: String) throws -> (directory: URL, executable: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let executable = directory.appendingPathComponent("sift-speakers")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return (directory, executable)
    }
}
