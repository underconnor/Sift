import CryptoKit
import Foundation
import SiftCore
import XCTest
@testable import SiftLocal

/// Offline file and accelerated live-caption measurements against the explicitly prepared public corpus.
final class LocalAccuracyBenchmarkTests: XCTestCase {
    private struct Manifest: Decodable {
        struct Item: Decodable {
            let key: String
            let path: String
            let sha256: String
            let language: String
            let referenceTerms: String?
        }
        let items: [Item]
    }

    private struct Row: Codable {
        let start: Double
        let end: Double
        let text: String
    }

    private struct Result: Codable {
        let key: String
        let segments: [Row]
        let elapsed: Double
        let error: String?
        var beforeStop: [Row]?
        var firstVisibleAudioOffset: Double?
    }

    private struct Run: Codable {
        let mode: String
        let model: String
        let manifestSHA256: String
        let prepareSeconds: Double
        var results: [Result] = []
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testPublicCorpusFileTranscription() async throws {
        try await measure(live: false)
    }

    func testPublicCorpusLiveCaptions() async throws {
        try await measure(live: true)
    }

    private func measure(live: Bool) async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = live ? "SIFT_ACCURACY_LIVE" : "SIFT_ACCURACY"
        guard let path = env[prefix + "_MANIFEST"], let destination = env[prefix + "_RESULTS"] else {
            throw XCTSkip("Set \(prefix)_MANIFEST and \(prefix)_RESULTS to measure prepared public speech.")
        }
        let source = URL(fileURLWithPath: path)
        let rawManifest = try Data(contentsOf: source)
        let manifest = try JSONDecoder().decode(Manifest.self, from: rawManifest)
        let engine = LocalTranscriptionEngine()
        let model = "openai_whisper-large-v3-v20240930_626MB"
        let clock = ProcessInfo.processInfo
        let start = clock.systemUptime
        try await engine.prepare(modelID: model)
        let autoLanguage = live && env["SIFT_ACCURACY_LIVE_LANGUAGE"] == "auto"
        let fileMode = manifest.items.contains { $0.referenceTerms != nil } ? "file-reference" : "file"
        var run = Run(mode: live ? (autoLanguage ? "live-auto" : "live") : fileMode, model: model, manifestSHA256: digest(rawManifest), prepareSeconds: clock.systemUptime - start)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        XCTAssertFalse(manifest.items.isEmpty)
        for item in manifest.items {
            let file = source.deletingLastPathComponent().appendingPathComponent(item.path)
            guard digest(try Data(contentsOf: file)) == item.sha256 else {
                XCTFail("Public fixture SHA-256 differs for \(item.key)")
                return
            }
            let begin = clock.systemUptime
            let result: Result
            do {
                if live {
                    let session = try await engine.makeSession(modelID: model, language: autoLanguage ? "auto" : item.language)
                    let observed = try await Self.feed(file, to: session)
                    result = Result(key: item.key, segments: observed.final, elapsed: clock.systemUptime - begin,
                                    error: nil, beforeStop: observed.visible, firstVisibleAudioOffset: observed.firstVisible)
                } else {
                    let segments = try await engine.transcribeFile(audioURL: file, modelID: model, language: item.language,
                                                                   context: item.referenceTerms ?? "")
                    result = Result(key: item.key, segments: Self.rows(segments), elapsed: clock.systemUptime - begin, error: nil)
                }
            } catch {
                result = Result(key: item.key, segments: [], elapsed: clock.systemUptime - begin,
                                error: String(describing: error))
                XCTFail("Transcription failed for \(item.key) with \(error)")
            }
            run.results.append(result)
            try encoder.encode(run).write(to: URL(fileURLWithPath: destination), options: .atomic)
        }
    }

    private static func rows(_ segments: [TranscriptSegment]) -> [Row] {
        segments.map { Row(start: $0.start, end: $0.end, text: $0.text) }
    }

    private static func feed(_ file: URL, to session: LocalCaptionSession) async throws
        -> (final: [Row], visible: [Row], firstVisible: Double?) {
        var confirmed: [Row] = []
        var provisional: [Row] = []
        var firstVisible: Double?
        var nextFrame = 0
        try await LocalAudioFile.read(file) { window, start in
            let base = Int((start * 16_000).rounded())
            // The file reader overlaps longer windows. Feed each source frame exactly once.
            var offset = max(0, nextFrame - base)
            while offset < window.count {
                let end = min(window.count, offset + 8_000)
                let update = try await session.append(samples: Array(window[offset..<end]),
                                                      startTime: Double(base + offset) / 16_000)
                if let update {
                    confirmed += rows(update.confirmed)
                    provisional = rows(update.provisional)
                    if firstVisible == nil, !confirmed.isEmpty || !provisional.isEmpty {
                        firstVisible = Double(base + end) / 16_000
                    }
                }
                offset = end
            }
            nextFrame = max(nextFrame, base + window.count)
        }
        let visible = confirmed + provisional
        let tail = try await session.finish()
        return (confirmed + rows(tail.confirmed) + rows(tail.provisional), visible, firstVisible)
    }
}
