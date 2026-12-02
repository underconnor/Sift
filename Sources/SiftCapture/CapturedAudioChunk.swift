import Accelerate
import AVFoundation
import SiftCore

/// Mono Float32 PCM at 16 kHz. Each source has its own continuous recording-relative clock.
public struct CapturedAudioChunk: Sendable {
    public let samples: [Float]
    public let start: Double
    public let source: AudioSource

    public init(samples: [Float], start: Double, source: AudioSource) {
        self.samples = samples
        self.start = start
        self.source = source
    }
}

/// Only the capture queue inspects the open writer. Other queues receive immutable progress.
struct PCMTrackProgress: Sendable {
    let source: AudioSource
    let url: URL
    let frames: Int64
    let rate: Double
    let channels: Int

    var batchFrames: Int64 {
        // Limit both callback cadence and transient native-channel allocation.
        max(1, min(Int64(rate / 4), Int64(262_144 / max(1, channels))))
    }
}

/// A slow callback reads behind the writers using the retained originals. The only cross-queue
/// backlog is one frame count per source. Conversion, file reads and callbacks share a serial queue.
final class LocalPCMFeed: @unchecked Sendable {
    typealias Handler = @Sendable (CapturedAudioChunk) -> Void
    // Nil means delivery has ended. All access uses lock; a callback runs outside the lock.
    private var handler: Handler?
    private let warn: @Sendable (String) -> Void
    private let lagChanged: @MainActor @Sendable (Bool) -> Void
    private let lock = NSLock()
    private var progress: [AudioSource: PCMTrackProgress] = [:]
    private var lastWake: [AudioSource: Int64] = [:]
    private var caughtUpTo: [AudioSource: Int64] = [:]
    private var lagging = false
    private var completion: ((String?) -> Void)?
    private let queue = DispatchQueue(label: "Sift.capture.local-pcm", qos: .userInitiated)
    private let wake: DispatchSourceUserDataAdd
    // Reader state and delayed retries are confined to queue.
    private var readers: [AudioSource: PCMTrackReader] = [:]
    private var failed: Set<AudioSource> = []
    private var retryCounts: [AudioSource: Int] = [:]
    private var waitingToRetry: Set<AudioSource> = []
    private var errorMessage: String?

    init(handler: @escaping Handler, warn: @escaping @Sendable (String) -> Void,
         lagChanged: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.handler = handler
        self.warn = warn
        self.lagChanged = lagChanged
        wake = DispatchSource.makeUserDataAddSource(queue: queue)
        wake.setEventHandler { [weak self] in self?.readAvailable() }
        wake.resume()
    }

    func offer(_ track: PCMTrackProgress) {
        let notify = lock.withLock {
            guard handler != nil else { return false }
            progress[track.source] = track
            updateLagLocked()
            guard track.frames - (lastWake[track.source] ?? 0) >= track.batchFrames else { return false }
            lastWake[track.source] = track.frames
            return true
        }
        if notify { wake.add(data: 1) }
    }

    private func updateLagLocked() {
        guard handler != nil else { return }
        let nowLagging = progress.values.contains { track in
            let delay = Double(track.frames - (caughtUpTo[track.source] ?? 0)) / track.rate
            return lagging ? delay > 0.5 : delay >= 2
        }
        guard nowLagging != lagging else { return }
        lagging = nowLagging
        DispatchQueue.main.async { [lagChanged] in lagChanged(nowLagging) }
    }

    /// Called once, after both originals have closed and the writers have published their final lengths.
    func finish(_ completion: @escaping (String?) -> Void) {
        let (ended, error) = lock.withLock {
            if handler == nil { return (true, errorMessage) }
            self.completion = completion
            return (false, nil)
        }
        if ended { completion(error) }
        else { wake.add(data: 1) }
    }

    /// Stops future admissions, including a drain already in progress. An admitted callback
    /// owns its chunk and can unwind independently of the original-file writer.
    func stopDelivery() {
        let (done, error) = lock.withLock {
            handler = nil
            let done = completion
            completion = nil
            if lagging {
                lagging = false
                DispatchQueue.main.async { [lagChanged] in lagChanged(false) }
            }
            return (done, errorMessage)
        }
        wake.cancel()
        done?(error)
    }

    private func deliver(_ chunk: CapturedAudioChunk) {
        let callback = lock.withLock { handler }
        callback?(chunk)
    }

    private func readAvailable() {
        let (tracks, closing) = lock.withLock { (progress, completion != nil) }
        var more = false
        // One batch per source per turn keeps a recovering source from starving the other input.
        for source in [AudioSource.microphone, .system] {
            guard lock.withLock({ handler != nil }) else { return }
            guard let track = tracks[source], !failed.contains(source), !waitingToRetry.contains(source) else { continue }
            do {
                let reader: PCMTrackReader
                if let previous = readers[source] { reader = previous }
                else {
                    reader = try PCMTrackReader(source: source, rate: track.rate) { [weak self] chunk in self?.deliver(chunk) }
                    readers[source] = reader
                }
                let available = track.frames - reader.framesRead
                if available >= track.batchFrames || (closing && available > 0) {
                    let count = min(available, track.batchFrames)
                    guard try reader.read(track, count: count) else {
                        // A growing CAF may expose its last page only after another write or close.
                        if closing { throw RetryableCAFRead("저장된 오디오의 끝부분을 읽을 수 없습니다.") }
                        continue
                    }
                    retryCounts[source] = nil
                }
                let remaining = track.frames - reader.framesRead
                if remaining >= track.batchFrames || (closing && remaining > 0) { more = true }
                if closing && remaining == 0 { try reader.finish() }
                lock.withLock {
                    caughtUpTo[source] = reader.framesRead
                    updateLagLocked()
                }
            } catch {
                if error is RetryableCAFRead, (retryCounts[source] ?? 0) < 3 {
                    retryCounts[source, default: 0] += 1
                    waitingToRetry.insert(source)
                    queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                        guard let self, self.lock.withLock({ self.handler != nil }) else { return }
                        self.waitingToRetry.remove(source)
                        self.wake.add(data: 1)
                    }
                    continue
                }
                failed.insert(source)
                let input = source == .microphone ? "마이크" : "시스템 오디오"
                let message = "\(input) 실시간 전사 입력을 전달하지 못했습니다. 원본은 별도로 보존됩니다. \(error.localizedDescription)"
                let warning: String? = lock.withLock {
                    guard handler != nil else { return nil }
                    errorMessage = [errorMessage, message].compactMap { $0 }.joined(separator: "\n")
                    return errorMessage
                }
                if let warning { warn(warning) }
            }
        }
        if more { wake.add(data: 1) }
        else if closing && waitingToRetry.isEmpty { stopDelivery() }
    }
}

/// Only file open/read can be replayed. Conversion may already have emitted part of a batch.
private struct RetryableCAFRead: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }

    static func fileIO<T>(_ operation: () throws -> T) throws -> T {
        do { return try operation() }
        catch {
            let ns = error as NSError
            let transient: Bool
            switch ns.domain {
            case NSPOSIXErrorDomain:
                transient = [EINTR, EAGAIN, EBUSY, EIO, ENOENT, EMFILE, ENFILE, ESTALE, ETIMEDOUT].contains { Int($0) == ns.code }
            case NSOSStatusErrorDomain, "com.apple.coreaudio.avfaudio":
                // AVAudioFile also returns 'wht?' on a temporarily missing CAF on macOS.
                transient = [kAudioFileUnspecifiedError, kAudioFileFileNotFoundError, kAudioFileEndOfFileError,
                             kAudioFileNotOpenError].contains { Int($0) == ns.code }
            case NSCocoaErrorDomain:
                transient = ns.code == NSFileReadNoSuchFileError || ns.code == NSFileReadUnknownError
            default:
                transient = false
            }
            if transient { throw Self(ns.localizedDescription) }
            throw error
        }
    }
}

/// A growing CAF reader cannot see later writes through an earlier AVAudioFile handle. Reopen
/// per batch, while preserving the resampler's filter and fractional phase for the whole source.
private final class PCMTrackReader {
    private let source: AudioSource
    private let handler: LocalPCMFeed.Handler
    private let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let output: AVAudioPCMBuffer
    private(set) var framesRead: Int64 = 0
    private var framesSent: Int64 = 0
    private var ended = false

    init(source: AudioSource, rate: Double, handler: @escaping LocalPCMFeed.Handler) throws {
        self.source = source
        self.handler = handler
        guard let input = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4_096) else {
            throw CaptureFailure("16 kHz PCM 버퍼를 만들 수 없습니다.")
        }
        inputFormat = input
        self.output = output
        if rate == 16_000 { converter = nil }
        else {
            guard let converter = AVAudioConverter(from: input, to: target) else {
                throw CaptureFailure("입력의 샘플레이트를 16 kHz로 변환할 수 없습니다.")
            }
            self.converter = converter
        }
    }

    func read(_ track: PCMTrackProgress, count: Int64) throws -> Bool {
        let file = try RetryableCAFRead.fileIO {
            try AVAudioFile(forReading: track.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        guard file.processingFormat.sampleRate == inputFormat.sampleRate,
              Int(file.processingFormat.channelCount) == track.channels else {
            throw CaptureFailure("녹음한 PCM 트랙의 형식이 변경되었습니다.")
        }
        guard file.length >= framesRead + count else { return false }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(count)) else {
            throw CaptureFailure("읽기용 PCM 버퍼를 만들 수 없습니다.")
        }
        file.framePosition = framesRead
        try RetryableCAFRead.fileIO { try file.read(into: buffer, frameCount: UInt32(count)) }
        guard buffer.frameLength == count else { return false }
        let mono = try downmix(buffer)
        framesRead += count
        if let converter { try convert(mono, with: converter) }
        else { send(mono, count: Int(mono.frameLength)) }
        return true
    }

    private func downmix(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard buffer.format.channelCount > 1 else { return buffer }
        guard let mono = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: buffer.frameLength),
              let planes = buffer.floatChannelData, let destination = mono.floatChannelData?[0] else {
            throw CaptureFailure("모노 PCM 버퍼를 만들 수 없습니다.")
        }
        mono.frameLength = buffer.frameLength
        let n = vDSP_Length(buffer.frameLength)
        memcpy(destination, planes[0], Int(n) * MemoryLayout<Float>.stride)
        for channel in 1..<Int(buffer.format.channelCount) {
            vDSP_vadd(destination, 1, planes[channel], 1, destination, 1, n)
        }
        var gain = 1 / Float(buffer.format.channelCount)
        vDSP_vsmul(destination, 1, &gain, destination, 1, n)
        return mono
    }

    private func convert(_ input: AVAudioPCMBuffer?, with converter: AVAudioConverter) throws {
        var offset: UInt32 = 0
        while true {
            output.frameLength = 0
            var error: NSError?
            var allocationFailed = false
            let status = converter.convert(to: output, error: &error) { requested, state in
                guard let input, offset < input.frameLength else {
                    state.pointee = input == nil ? .endOfStream : .noDataNow
                    return nil
                }
                let count = min(requested, input.frameLength - offset)
                if offset == 0 && count == input.frameLength {
                    offset += count
                    state.pointee = .haveData
                    return input
                }
                guard count > 0, let part = AVAudioPCMBuffer(pcmFormat: self.inputFormat, frameCapacity: count) else {
                    allocationFailed = true
                    state.pointee = .noDataNow
                    return nil
                }
                part.frameLength = count
                memcpy(part.floatChannelData![0], input.floatChannelData![0].advanced(by: Int(offset)),
                       Int(count) * MemoryLayout<Float>.stride)
                offset += count
                state.pointee = .haveData
                return part
            }
            guard status != .error, !allocationFailed else { throw error ?? CaptureFailure("PCM 변환에 실패했습니다.") }
            send(output, count: Int(output.frameLength))
            if status == .endOfStream || status == .inputRanDry { break }
            guard output.frameLength > 0 else { throw CaptureFailure("PCM 변환이 진행되지 않았습니다.") }
        }
        if let input, offset != input.frameLength { throw CaptureFailure("PCM 변환기가 모든 입력 샘플을 읽지 못했습니다.") }
    }

    private func send(_ buffer: AVAudioPCMBuffer, count: Int) {
        guard count > 0 else { return }
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: count))
        handler(CapturedAudioChunk(samples: samples, start: Double(framesSent) / 16_000, source: source))
        framesSent += Int64(count)
    }

    func finish() throws {
        guard !ended else { return }
        ended = true
        if let converter { try convert(nil, with: converter) }
    }
}
