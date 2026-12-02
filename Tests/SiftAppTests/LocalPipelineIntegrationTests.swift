import AVFoundation
import Foundation
import XCTest
import SiftCore
import SiftCapture
@testable import SiftApp

/// Opt in with public/generated PCM fixtures; never reads the recording library.
@MainActor
final class LocalPipelineIntegrationTests: XCTestCase {
    func testRealOfflineTwoInputPipelinePublishesBeforeStop() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let koPath = env["SIFT_REAL_KO_AUDIO"], let enPath = env["SIFT_REAL_EN_AUDIO"],
              let root = env["SIFT_REAL_MODELS"] else {
            throw XCTSkip("Set explicit public speech fixtures and installed model root for real inference")
        }
        let korean = try samples(at: koPath), english = try samples(at: enPath)
        let modelID = "openai_whisper-large-v3-v20240930_626MB"
        let controller = LocalWorkspaceController(modelsDirectory: URL(fileURLWithPath: root))
        let prepareStart = Date()
        await controller.refresh(modelID: modelID, summaryModel: .balanced, prewarm: true)
        XCTAssertTrue(controller.ready, controller.status)
        print("SIFT_REAL preparation_seconds=\(Date().timeIntervalSince(prepareStart))")
        var visible: [TranscriptSegment] = []
        var firstText: Double?
        let began = Date()
        let callback = controller.begin(id: UUID(), modelID: modelID, language: "auto", source: .mixed) { rows in
            visible = rows
            if firstText == nil, !rows.isEmpty { firstText = Date().timeIntervalSince(began) }
        }
        for offset in stride(from: 0, to: max(korean.count, english.count), by: 4_000) {
            let deadline = Double(offset + 4_000) / 16_000
            let remaining = deadline - Date().timeIntervalSince(began)
            if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
            for (source, data) in [(AudioSource.microphone, korean), (.system, english)] where offset < data.count {
                let chunk = CapturedAudioChunk(samples: Array(data[offset..<min(offset + 4_000, data.count)]), start: Double(offset) / 16_000, source: source)
                await Task.detached { callback(chunk) }.value
            }
        }
        let live = visible.map(\.text).joined(separator: " ")
        XCTAssertNotNil(firstText, "The actual app controller must publish before stop")
        XCTAssertTrue(live.contains("안녕"), live)
        XCTAssertTrue(live.lowercased().contains("country"), live)
        let stopStart = Date()
        let frozen = controller.endLive()
        let stopSeconds = Date().timeIntervalSince(stopStart)
        XCTAssertLessThan(stopSeconds, 0.25)
        XCTAssertEqual(frozen.segments, visible)
        XCTAssertGreaterThanOrEqual(frozen.finalizeFrom, 0)
        print("SIFT_REAL first_text_seconds=\(firstText ?? -1) feed_wall_seconds=\(Date().timeIntervalSince(began)) stop_detach_seconds=\(stopSeconds) finalization_start=\(frozen.finalizeFrom)")
        print("SIFT_REAL live_text=\(live)")
        let tail = try await controller.engine.transcribeFile(audioURL: URL(fileURLWithPath: koPath), modelID: modelID, language: "ko", startTime: 5)
        XCTAssertTrue(tail.allSatisfy { $0.start >= 5 })
        XCTAssertTrue(tail.map(\.text).joined().contains("금요일"), tail.map(\.text).joined())
    }

    private func samples(at path: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
        XCTAssertEqual(file.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData?[0]), count: Int(buffer.frameLength)))
    }
}
