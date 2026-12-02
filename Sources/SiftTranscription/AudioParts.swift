import AVFoundation
import Foundation
import UniformTypeIdentifiers

struct AudioPart {
    let index: Int
    let start: Double
    let duration: Double
    let wav: Data
}

/// Decode a single selected track and emit bounded, standalone WAV files. The sample
/// buffer timebase survives conversion and gaps without assigning speech to missing time.
enum AudioParts {
    static let rate = 16_000
    static let maximumSeconds = 240

    static func read(url: URL, seconds: Int,
                     consume: (AudioPart) async throws -> Void) async throws {
        guard (1...maximumSeconds).contains(seconds), let file = LocalInputFile(url: url) else { throw ProviderError.audio }
        defer { try? file.handle.close() }
        let asset = asset(for: file, filenameExtension: url.pathExtension)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first, tracks.count == 1 else { throw ProviderError.audio }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ProviderError.audio }
        reader.add(output)
        guard reader.startReading() else { throw ProviderError.audio }
        defer { if reader.status == .reading { reader.cancelReading() } }

        let capacity = seconds * rate * 2
        let bytesPerSecond = Double(rate * 2)
        var pcm = Data()
        pcm.reserveCapacity(capacity)
        var start = 0.0
        var partIndex = 0

        func flush() async throws {
            guard !pcm.isEmpty else { return }
            let part = AudioPart(index: partIndex, start: start, duration: Double(pcm.count) / bytesPerSecond,
                                 wav: wavFile(pcm))
            try Task.checkCancellation()
            try await consume(part)
            partIndex += 1
            pcm.removeAll(keepingCapacity: true)
        }

        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let frames = CMSampleBufferGetNumSamples(sample)
            if frames == 0 { continue }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { throw ProviderError.audio }
            let length = CMBlockBufferGetDataLength(block)
            guard length == frames * 2 else { throw ProviderError.audio }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            var position = 2 * (try firstFrame(at: time, count: frames))
            if position == length { continue }
            let firstTime = max(0, time + Double(position) / bytesPerSecond)
            if !pcm.isEmpty && abs(firstTime - start - Double(pcm.count) / bytesPerSecond) > 0.002 {
                try await flush()
            }
            while position < length {
                if pcm.isEmpty { start = max(0, time + Double(position) / bytesPerSecond) }
                let count = min(length - position, capacity - pcm.count)
                let offset = pcm.count
                pcm.count += count
                let status = pcm.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: position, dataLength: count,
                                               destination: $0.baseAddress!.advanced(by: offset))
                }
                guard status == kCMBlockBufferNoErr else { throw ProviderError.audio }
                position += count
                if pcm.count == capacity { try await flush() }
            }
        }
        guard reader.status == .completed else { throw ProviderError.audio }
        try await flush()
        guard partIndex > 0 else { throw ProviderError.audio }
    }

    /// Priming audio before the start of the recording has no session-relative time.
    static func firstFrame(at time: Double, count: Int) throws -> Int {
        guard time.isFinite, count >= 0 else { throw ProviderError.audio }
        guard time < 0 else { return 0 }
        guard -time < Double(count) / Double(rate) else { return count }
        return Int(ceil(-time * Double(rate)))
    }

    static func asset(for file: LocalInputFile, filenameExtension: String) -> AVURLAsset {
        // A descriptor URL pins the originally opened file across renames. Supply
        // the container type because the descriptor path has no filename extension.
        let ext = filenameExtension.lowercased()
        let commonMIME = ["caf": "audio/x-caf", "aifc": "audio/aiff", "wav": "audio/wav", "wave": "audio/wav"]
        var options: [String: Any] = [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetShouldSupportAliasDataReferencesKey: false
        ]
        if let mime = commonMIME[ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType {
            options[AVURLAssetOverrideMIMETypeKey] = mime
        }
        return AVURLAsset(url: URL(fileURLWithPath: "/dev/fd/\(file.handle.fileDescriptor)"), options: options)
    }

    private static func wavFile(_ pcm: Data) -> Data {
        var data = Data()
        data.reserveCapacity(44 + pcm.count)
        func append<T: FixedWidthInteger>(_ integer: T) {
            var value = integer.littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + pcm.count))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
