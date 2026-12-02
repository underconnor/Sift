import AVFoundation
import Darwin
import Foundation
import UniformTypeIdentifiers

/// Read local audio or the audio track of a movie a window at a time.
enum LocalAudioFile {
    static let windowFrames = 25 * 16_000
    private static let overlapFrames = 5 * 16_000

    /// Keep quiet speech and normal pauses intact. Split long runs of digital silence
    /// so that speech on opposite sides of an edit isn't decoded as one utterance.
    static func speechRanges(in samples: [Float]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        var silence: Int?
        let padding = 1600
        for i in samples.indices {
            if abs(samples[i]) <= 0.000001 {
                if silence == nil { silence = i }
            } else {
                if let silence, i - silence >= 32_000 {
                    if silence > start { ranges.append(start..<(silence + padding)) }
                    start = i - padding
                }
                silence = nil
            }
        }
        if let silence, samples.count - silence >= 32_000 {
            if silence > start { ranges.append(start..<(silence + padding)) }
        } else if start < samples.count {
            ranges.append(start..<samples.count)
        }
        return ranges
    }

    static func read(_ url: URL, startTime: Double = 0, consume: ([Float], Double) async throws -> Void) async throws {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
              !url.path(percentEncoded: false).utf8.contains(0), startTime.isFinite, startTime >= 0
        else { throw LocalSpeechError.invalidAudio }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw LocalSpeechError.invalidAudio }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG else { throw LocalSpeechError.invalidAudio }
        var options: [String: Any] = [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
                                      AVURLAssetShouldSupportAliasDataReferencesKey: false]
        let ext = url.pathExtension.lowercased()
        let mime = ["caf": "audio/x-caf", "aifc": "audio/aiff", "wav": "audio/wav", "wave": "audio/wav"][ext]
            ?? UTType(filenameExtension: ext)?.preferredMIMEType
        if let mime { options[AVURLAssetOverrideMIMETypeKey] = mime }
        let asset = AVURLAsset(url: URL(fileURLWithPath: "/dev/fd/\(fd)"), options: options)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first, tracks.count == 1 else { throw LocalSpeechError.invalidAudio }
        let reader = try AVAssetReader(asset: asset)
        if startTime > 0 {
            let duration = try await asset.load(.duration)
            guard duration.isNumeric else { throw LocalSpeechError.invalidAudio }
            guard startTime < duration.seconds else { return }
            let cut = CMTime(seconds: startTime, preferredTimescale: 16_000)
            reader.timeRange = CMTimeRange(start: cut, end: duration)
        }
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LocalSpeechError.invalidAudio }
        reader.add(output)
        guard reader.startReading() else { throw LocalSpeechError.invalidAudio }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var pcm: [Float] = []
        var offset = 0.0
        var readFrames = false
        var hasNewFrames = false
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let n = CMSampleBufferGetNumSamples(sample)
            guard n > 0 else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time.isFinite, let block = CMSampleBufferGetDataBuffer(sample), CMBlockBufferGetDataLength(block) == n * 4
            else { throw LocalSpeechError.invalidAudio }
            let first = Int(min(Double(n), ceil(max(0, startTime - time) * 16_000)))
            guard first < n else { continue }
            let firstTime = max(0, time + Double(first) / 16_000)
            if !pcm.isEmpty && abs(firstTime - offset - Double(pcm.count) / 16_000) > 0.002 {
                if hasNewFrames { try await consume(pcm, offset) }
                pcm.removeAll(keepingCapacity: true)
                hasNewFrames = false
            }
            var position = first
            while position < n {
                if pcm.isEmpty { offset = max(0, time + Double(position) / 16_000) }
                let length = min(n - position, windowFrames - pcm.count)
                let base = pcm.count
                pcm.append(contentsOf: repeatElement(0, count: length))
                let status = pcm.withUnsafeMutableBytes { bytes in
                    CMBlockBufferCopyDataBytes(block, atOffset: position * 4, dataLength: length * 4,
                                               destination: bytes.baseAddress!.advanced(by: base * 4))
                }
                guard status == kCMBlockBufferNoErr else { throw LocalSpeechError.invalidAudio }
                readFrames = true
                hasNewFrames = true
                position += length
                if pcm.count == windowFrames {
                    try await consume(pcm, offset)
                    pcm.removeFirst(windowFrames - overlapFrames)
                    offset += Double(windowFrames - overlapFrames) / 16_000
                    hasNewFrames = false
                }
            }
        }
        guard reader.status == .completed, readFrames else { throw LocalSpeechError.invalidAudio }
        if hasNewFrames { try await consume(pcm, offset) }
    }
}

