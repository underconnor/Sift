import AVFoundation
import Foundation
import SpeakerKit
import WhisperKit

extension LocalSpeakerService {
    /// Entry point for the bundled read-only helper process. The UI uses diarize(audioURL:).
    public static func runHelper() async -> Int32 {
        do {
            let input = FileHandle.standardInput
            var data = Data()
            while let part = try input.read(upToCount: 8_192), !part.isEmpty {
                guard data.count + part.count <= 32_768 else { throw LocalSpeakerError.invalidOutput }
                data.append(part)
            }
            let request = try JSONDecoder().decode(SpeakerRequest.self, from: data)
            guard Self.isSupported else { throw LocalSpeakerError.unsupported }
            let modelDirectory = URL(fileURLWithPath: request.modelPath, isDirectory: true)
            guard LocalSpeakerService(modelDirectory: modelDirectory).isInstalled else { throw LocalSpeakerError.modelMissing }
            let intervals = try await analyze(audioPath: request.audioPath, modelPath: request.modelPath)
            let response = try JSONEncoder().encode(SpeakerResponse(intervals: intervals, error: nil))
            guard response.count <= SpeakerHelperProcess.maxOutputBytes else { throw LocalSpeakerError.invalidOutput }
            try FileHandle.standardOutput.write(contentsOf: response)
            return 0
        } catch {
            let response = SpeakerResponse(intervals: nil, error: (error as? LocalSpeakerError) ?? .inferenceFailed)
            if let data = try? JSONEncoder().encode(response) { try? FileHandle.standardOutput.write(contentsOf: data) }
            return 1
        }
    }

    private static func analyze(audioPath: String, modelPath: String) async throws -> [SpeakerInterval] {
        let audioURL = URL(fileURLWithPath: audioPath)
        guard let file = try? AVAudioFile(forReading: audioURL), file.length > 0,
              file.fileFormat.sampleRate.isFinite, file.fileFormat.sampleRate > 0 else { throw LocalSpeakerError.unreadableAudio }
        let duration = Double(file.length) / file.fileFormat.sampleRate
        // The pinned loader narrows original frame count to UInt32. Its diarizer retains
        // the decoded float buffer plus conversions/copies during batch clustering.
        let floatBytes = duration * 16_000 * 4
        guard file.length <= Int64(UInt32.max), floatBytes * 4 <= Double(ProcessInfo.processInfo.physicalMemory) / 2 else {
            throw LocalSpeakerError.audioTooLarge
        }
        guard let samples = try? AudioProcessor.loadAudioAsFloatArray(fromPath: audioPath), !samples.isEmpty else {
            throw LocalSpeakerError.unreadableAudio
        }
        let actualDuration = Double(samples.count) / 16_000
        let config = PyannoteConfig(modelFolder: modelPath, download: false, verbose: false,
                                    concurrentSegmenterWorkers: 2, concurrentEmbedderWorkers: 2)
        let kit = try await SpeakerKit(config)
        let options = PyannoteDiarizationOptions(useExclusiveReconciliation: false, centroidSource: .trainableOnly)
        let output = try await kit.diarize(audioArray: samples, options: options)
        guard output.segments.count <= SpeakerHelperProcess.maxIntervals else { throw LocalSpeakerError.invalidOutput }
        // Preserve overlaps and mark clusters lacking any clean embedding as uncertain.
        // Anonymous numbers follow first speech in this recording, independent of the raw cluster IDs.
        var speakers = [Int: Int]()
        var intervals = [SpeakerInterval]()
        for segment in output.segments {
            let start = Double(segment.startTime)
            let end = min(Double(segment.endTime), actualDuration)
            guard start.isFinite, start >= 0, end.isFinite, end > start else { continue }
            var speaker = 0
            if let id = segment.speaker.speakerId, output.speakerCentroidEmbeddings[id] != nil {
                if speakers[id] == nil { speakers[id] = speakers.count + 1 }
                speaker = speakers[id] ?? 0
            }
            intervals.append(.init(start: start, end: end, speaker: speaker))
        }
        return intervals
    }
}
