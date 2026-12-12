import AVFoundation
import Darwin
import SiftCore

struct CaptureFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension AVAudioFormat {
    func requireWritablePCM() throws {
        guard commonFormat != .otherFormat else {
            throw CaptureFailure("이 입력의 PCM 형식을 저장할 수 없습니다. 오디오 MIDI 설정에서 16/32비트 정수 또는 부동 소수점 형식을 선택해 주세요.")
        }
    }
}

extension AVAudioPCMBuffer {
    var durationSeconds: Double { Double(frameLength) / format.sampleRate }

    /// A tap owns its storage only for the callback. Copy each plane with its actual frame stride.
    func copied(from firstFrame: Int = 0, to endFrame: Int? = nil) throws -> AVAudioPCMBuffer {
        let end = endFrame ?? Int(frameLength)
        let count = end - firstFrame
        guard firstFrame >= 0, end <= Int(frameLength), count > 0,
              let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
            throw CaptureFailure("Could not allocate an audio buffer.")
        }
        result.frameLength = AVAudioFrameCount(count)
        let stride = Int(format.streamDescription.pointee.mBytesPerFrame)
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        let destination = UnsafeMutableAudioBufferListPointer(result.mutableAudioBufferList)
        for index in source.indices {
            guard let input = source[index].mData, let output = destination[index].mData,
                  (firstFrame + count) * stride <= Int(source[index].mDataByteSize) else {
                throw CaptureFailure("The audio input returned an incomplete PCM buffer.")
            }
            memcpy(output, input.advanced(by: firstFrame * stride), count * stride)
        }
        return result
    }
}

/// A native-rate PCM original whose frame zero is the shared recording epoch.
/// Only the recording's serial audio queue accesses a track.
final class AlignedTrack {
    private let directory: URL
    private let source: AudioSource
    private var file: AVAudioFile?
    private var framesWritten: AVAudioFramePosition = 0
    private var closed = false

    init(directory: URL, source: AudioSource) {
        self.directory = directory
        self.source = source
    }

    var pcmProgress: PCMTrackProgress? {
        guard let file, framesWritten > 0 else { return nil }
        let format = file.processingFormat
        return PCMTrackProgress(source: source, url: file.url, frames: framesWritten, rate: format.sampleRate,
                                channels: Int(format.channelCount))
    }

    func append(_ buffer: AVAudioPCMBuffer, at seconds: Double, alignExactly: Bool = false) throws {
        guard !closed, buffer.frameLength > 0 else { return }
        let rate = buffer.format.sampleRate
        guard seconds.isFinite, rate.isFinite, rate > 0, abs(seconds * rate) < Double(Int64.max / 2) else {
            throw CaptureFailure("The input supplied an invalid timestamp or sample rate.")
        }
        if file == nil {
            try buffer.format.requireWritablePCM()
            var settings = buffer.format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let name = source == .microphone ? "microphone" : "system"
            // CAF has a 64-bit data size; a stereo float WAV would hit its 4 GiB limit in about three hours.
            let url = Self.availableURL(directory: directory, name: name, ext: "caf")
            let fd = open(url.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            Darwin.close(fd)
            do {
                file = try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
        guard let file, file.processingFormat == buffer.format ||
                (file.processingFormat.streamDescription.pointee.mFormatFlags == buffer.format.streamDescription.pointee.mFormatFlags &&
                 file.processingFormat.sampleRate == rate && file.processingFormat.channelCount == buffer.format.channelCount) else {
            throw CaptureFailure("An input changed its PCM format during capture. Its earlier audio was retained.")
        }
        // Tolerate device clock jitter only between packets in the same active period.
        var difference = Int64((seconds * rate).rounded()) - framesWritten
        if !alignExactly, framesWritten > 0, abs(difference) < Int64(rate / 1_000) { difference = 0 }
        if difference > 0 {
            try writeSilence(frames: difference, to: file)
            difference = 0
        }
        guard -difference < Int64(buffer.frameLength) else { return }
        let chunk = difference < 0 ? try buffer.copied(from: Int(-difference)) : buffer
        try file.write(from: chunk)
        framesWritten += Int64(chunk.frameLength)
    }

    func pad(to seconds: Double) throws {
        guard !closed, let file, framesWritten > 0, seconds.isFinite else { return }
        let frames = Int64((seconds * file.processingFormat.sampleRate).rounded()) - framesWritten
        if frames > 0 { try writeSilence(frames: frames, to: file) }
    }

    private func writeSilence(frames: Int64, to file: AVAudioFile) throws {
        let capacity = AVAudioFrameCount(min(frames, 8_192))
        guard let silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else {
            throw CaptureFailure("Could not allocate silence for an input gap.")
        }
        silence.frameLength = capacity
        for plane in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
            if let data = plane.mData { memset(data, 0, Int(plane.mDataByteSize)) }
        }
        var remaining = frames
        while remaining > 0 {
            silence.frameLength = AVAudioFrameCount(min(remaining, Int64(capacity)))
            try file.write(from: silence)
            framesWritten += Int64(silence.frameLength)
            remaining -= Int64(silence.frameLength)
        }
    }

    func close() -> AudioAsset? {
        closed = true
        guard let writer = file else { return nil }
        let url = writer.url
        let duration = Double(framesWritten) / writer.processingFormat.sampleRate
        if #available(macOS 15.0, *) { writer.close() }
        file = nil
        guard framesWritten > 0 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return AudioAsset(relativePath: url.lastPathComponent, source: source, duration: duration)
    }

    static func availableURL(directory: URL, name: String, ext: String) -> URL {
        let desired = directory.appendingPathComponent(name).appendingPathExtension(ext)
        var info = stat()
        guard lstat(desired.path, &info) == 0 else { return desired }
        return directory.appendingPathComponent("\(name)-\(UUID().uuidString)").appendingPathExtension(ext)
    }
}

/// Makes a local, provider-compatible AAC file. Each input already carries its session offset.
public enum CaptureAudioExporter {
    public static func export(tracks: [URL], to output: URL) async throws {
        try Task.checkCancellation()
        guard !tracks.isEmpty, !FileManager.default.fileExists(atPath: output.path) else {
            throw CaptureFailure("Mix export needs audio input and a new output file.")
        }
        let composition = AVMutableComposition()
        let mix = AVMutableAudioMix()
        var parameters = [AVAudioMixInputParameters]()
        for url in tracks {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url)
            guard let input = try await asset.loadTracks(withMediaType: .audio).first,
                  let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw CaptureFailure("Could not read the audio track in \(url.lastPathComponent).")
            }
            let range = try await input.load(.timeRange)
            try track.insertTimeRange(range, of: input, at: .zero)
            let parameter = AVMutableAudioMixInputParameters(track: track)
            parameter.setVolume(1 / Float(tracks.count), at: .zero)
            parameters.append(parameter)
        }
        mix.inputParameters = parameters
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw CaptureFailure("The AAC mix exporter is unavailable.")
        }
        let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }
        exporter.audioMix = mix
        try Task.checkCancellation()
        if #available(macOS 15.0, *) {
            try await exporter.export(to: temporary, as: .m4a)
        } else {
            exporter.outputURL = temporary
            exporter.outputFileType = .m4a
            try await LegacyAACExport(exporter).run()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: output)
    }
}

/// After initial configuration, every access to the macOS 14 exporter is confined to queue.
/// Cancellation can arrive before start, while exporting, or after the completion callback.
@available(macOS, introduced: 14.0, obsoleted: 15.0)
private final class LegacyAACExport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Sift.capture.legacy-export")
    private let exporter: AVAssetExportSession
    private var cancelled = false

    init(_ exporter: AVAssetExportSession) { self.exporter = exporter }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                queue.async {
                    guard !self.cancelled else { done.resume(throwing: CancellationError()); return }
                    self.exporter.exportAsynchronously {
                        self.queue.async {
                            if self.cancelled || self.exporter.status == .cancelled {
                                done.resume(throwing: CancellationError())
                            } else if self.exporter.status == .completed {
                                done.resume()
                            } else {
                                done.resume(throwing: self.exporter.error ?? CaptureFailure("The recording mix could not be exported."))
                            }
                        }
                    }
                }
            }
        } onCancel: {
            self.queue.async {
                self.cancelled = true
                self.exporter.cancelExport()
            }
        }
    }
}
