import AVFoundation
import Accelerate
import SoundAnalysis

/// The OS-supplied classifier runs locally. Its speech and whispering labels can
/// distinguish quiet voices from stationary noise and isolated, loud transients.
/// WhisperKit 1.1.1 does not populate the decoder's no-speech probability.
final class LocalSpeechActivity {
    private static let rate = 16_000

    private let request: SNClassifySoundRequest
    private let format: AVAudioFormat

    init() throws {
        request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 1, preferredTimescale: 16_000)
        request.overlapFactor = 0.5
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw LocalSpeechError.invalidAudio
        }
        self.format = format
    }

    struct Observation: Sendable {
        let start: Int
        let end: Int
        let confidence: Double
    }

    /// Give the classifier and decoder a usable level on very quiet input.
    /// Cap the gain on near-silence and keep the captured PCM and timestamps intact.
    static func analysisSamples(_ samples: [Float]) -> [Float]? {
        guard !samples.isEmpty else { return nil }
        let peak = vDSP.maximumMagnitude(samples)
        guard peak > 0.000001 else { return nil }
        guard peak < 0.01 else { return samples }
        return vDSP.multiply(min(12, 0.01 / peak), samples)
    }

    private final class Observer: NSObject, SNResultsObserving {
        let output: AsyncThrowingStream<Observation, Error>.Continuation
        init(_ output: AsyncThrowingStream<Observation, Error>.Continuation) { self.output = output }

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let speech = result.classification(forIdentifier: "speech")?.confidence ?? 0
            let whisper = result.classification(forIdentifier: "whispering")?.confidence ?? 0
            let start = Int((result.timeRange.start.seconds * Double(rate)).rounded())
            let end = Int((result.timeRange.end.seconds * Double(rate)).rounded())
            output.yield(.init(start: start, end: end, confidence: max(speech, whisper)))
        }

        func requestDidComplete(_ request: SNRequest) { output.finish() }
        func request(_ request: SNRequest, didFailWithError error: Error) { output.finish(throwing: error) }
    }

    /// One instance belongs to one serialized live session or file job. Each bounded
    /// buffer is a fresh hypothesis; padding includes its final partial analysis window.
    func regions(in samples: [Float]) async throws -> [Range<Int>] {
        guard let analysis = Self.analysisSamples(samples) else { return [] }
        let window = Int((request.windowDuration.seconds * Double(Self.rate)).rounded())
        let hop = max(1, window / 2)
        let size = window + ((max(0, samples.count - window) + hop - 1) / hop) * hop
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)),
              let data = buffer.floatChannelData?[0] else { throw LocalSpeechError.invalidAudio }
        buffer.frameLength = buffer.frameCapacity
        analysis.withUnsafeBufferPointer { data.update(from: $0.baseAddress!, count: $0.count) }
        if size > samples.count { (data + samples.count).update(repeating: 0, count: size - samples.count) }

        let analyzer = SNAudioStreamAnalyzer(format: format)
        let (results, output) = AsyncThrowingStream<Observation, Error>.makeStream()
        let observer = Observer(output)
        try analyzer.add(request, withObserver: observer)
        defer { analyzer.removeAllRequests() }
        analyzer.analyze(buffer, atAudioFramePosition: 0)
        analyzer.completeAnalysis()
        var observations: [Observation] = []
        for try await observation in results {
            try Task.checkCancellation()
            observations.append(observation)
        }
        try Task.checkCancellation()
        return Self.speechRegions(observations, count: samples.count)
    }

    static func speechRegions(_ observations: [Observation], count: Int) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        var end = -1
        var admitted = false
        let padding = rate / 4
        func finishRegion() {
            guard admitted else { return }
            let lower = max(0, start - padding)
            let upper = min(count, end + padding)
            guard lower < upper else { return }
            if let previous = result.last, previous.upperBound >= lower {
                result[result.count - 1] = previous.lowerBound..<max(previous.upperBound, upper)
            } else {
                result.append(lower..<upper)
            }
        }
        for sample in observations where sample.confidence >= 0.15 {
            if sample.start > end {
                finishRegion()
                start = sample.start
                admitted = false
            }
            end = sample.end
            if sample.confidence >= 0.35 { admitted = true }
        }
        finishRegion()
        return result
    }
}
