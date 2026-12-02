import AVFoundation
import SiftCore
import XCTest
@testable import SiftApp

@MainActor
final class CloudMixRecoveryTests: XCTestCase {
    func testUnmixedCloudEstimateAndRetryUseBothOriginalTracks() async throws {
        let mic = AudioAsset(relativePath: "microphone.caf", source: .microphone, duration: 0.25)
        let system = AudioAsset(relativePath: "system.caf", source: .system, duration: 0.75)
        let originals = [mic, system]
        let document = RecordingDocument(title: "Mix retry", duration: 0.5, audioFiles: originals)
        let (model, store) = try workspace(for: document, apiKeyLoader: {
            XCTFail("Estimation and local mixing must not use a key")
            return nil
        })
        let directory = try store.directory(for: document.id)
        let urls = originals.map { directory.appendingPathComponent($0.relativePath) }
        try writeTone(to: urls[0], duration: mic.duration, start: 0, frequency: 440)
        try writeTone(to: urls[1], duration: system.duration, start: 0.5, frequency: 660)
        let originalBytes = try urls.map { try Data(contentsOf: $0) }

        model.requestCloud(.transcribe)
        defer { model.dismissCloudConsent() }
        XCTAssertTrue(model.showCloudConsent)
        let preset = try XCTUnwrap(model.pendingCloudPreset)
        XCTAssertGreaterThan(preset.minuteRate, 0)
        XCTAssertEqual(model.pendingCloudEstimate, system.duration / 60 * preset.minuteRate, accuracy: 1e-12)
        let prepared = await model.prepareLocalMix(id: document.id)
        XCTAssertTrue(prepared)
        let assets = try store.load(id: document.id).audioFiles
        XCTAssertEqual(assets.filter { $0.source != .mixed }, originals)
        XCTAssertEqual(assets.count, 3)
        let mix = try XCTUnwrap(assets.first { $0.source == .mixed })
        XCTAssertEqual(mix.duration, system.duration)
        let output = try store.audioURL(recordingID: document.id, asset: mix)
        let audio = try AVAudioFile(forReading: output, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: frames)
        let rate = audio.processingFormat.sampleRate
        XCTAssertEqual(Double(frames.frameLength) / rate, system.duration, accuracy: 0.035)
        let samples = try XCTUnwrap(frames.floatChannelData)[0]
        // The early window contains only microphone input. The late one contains only system input.
        for start in [0.08, 0.60] {
            let lower = Int(start * rate)
            let upper = min(Int((start + 0.05) * rate), Int(frames.frameLength))
            guard lower < upper else { XCTFail("Mix is missing audio at \(start) seconds"); continue }
            let peak = (lower..<upper).map { abs(samples[$0]) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0.04)
        }
        let filesBeforeRetry = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let mixedBytes = try Data(contentsOf: output)
        let retried = await model.prepareLocalMix(id: document.id)
        XCTAssertTrue(retried)
        XCTAssertEqual(try store.load(id: document.id).audioFiles, assets)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), filesBeforeRetry)
        XCTAssertEqual(try Data(contentsOf: output), mixedBytes)
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, originalBytes)

        // A missing derived mix can be recreated from the retained originals.
        try FileManager.default.removeItem(at: output)
        let recovered = await model.prepareLocalMix(id: document.id)
        XCTAssertTrue(recovered)
        let restored = try store.load(id: document.id).audioFiles
        XCTAssertEqual(restored.filter { $0.source != .mixed }, originals)
        let replacement = try XCTUnwrap(restored.first { $0.source == .mixed })
        XCTAssertNotEqual(replacement.id, mix.id)
        XCTAssertEqual(restored.filter { $0.source == .mixed }.count, 1)
        XCTAssertGreaterThan(try Data(contentsOf: store.audioURL(recordingID: document.id, asset: replacement)).count, 0)
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, originalBytes)
    }

    private func writeTone(to url: URL, duration: Double, start: Double, frequency: Double) throws {
        let rate = 16_000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let count = AVAudioFrameCount(duration * rate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for frame in 0..<Int(count) {
            let time = Double(frame) / rate
            samples[frame] = time >= start ? Float(0.4 * sin(2 * .pi * frequency * time)) : 0
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
