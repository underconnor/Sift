import Accelerate
import AVFoundation
import ScreenCaptureKit
import SiftCore

struct CaptureResult {
    let assets: [AudioAsset]
    let error: String?
    let segments: [TranscriptSegment]
    let pcmError: String?
}

/// SCStream calls the output on queue. The AVAudioEngine tap copies before queuing its short-lived buffer.
final class CaptureAudioIO: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "Sift.capture.audio", qos: .userInitiated)
    let source: AudioSource
    let directory: URL
    // Configured before devices start. Subsequent access to captures, writers and captions is queue-confined.
    private var captions: LocalCaptions?
    private let micSlots = DispatchSemaphore(value: 24)
    private let microphone: AlignedTrack
    private let system: AlignedTrack
    private var epoch: Double?
    private var cutoff: Double?
    private var ended = false
    private var failure: String?
    private var lastMeter = 0.0
    private var peak: Float = 0
    private let onLevel: (Float) -> Void
    private let onFailure: (String) -> Void
    private let pcmFeed: LocalPCMFeed?

    init(directory: URL, source: AudioSource, onLevel: @escaping (Float) -> Void, onFailure: @escaping (String) -> Void,
         onPCMChunk: LocalPCMFeed.Handler? = nil, onPCMError: @escaping @Sendable (String) -> Void = { _ in },
         onPCMLag: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }) {
        self.directory = directory
        self.source = source
        self.onLevel = onLevel
        self.onFailure = onFailure
        pcmFeed = onPCMChunk.map { LocalPCMFeed(handler: $0, warn: onPCMError, lagChanged: onPCMLag) }
        microphone = AlignedTrack(directory: directory, source: .microphone)
        system = AlignedTrack(directory: directory, source: .system)
    }

    static var hostTime: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    func installCaptions(_ captions: LocalCaptions) { queue.sync { self.captions = captions } }

    func arm() throws -> Double {
        try queue.sync {
            if let failure { throw CaptureFailure(failure) }
            let now = Self.hostTime
            epoch = now
            return now
        }
    }

    func acceptMicrophone(_ buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        guard buffer.frameLength > 0 else { return }
        let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : Self.hostTime - buffer.durationSeconds
        guard micSlots.wait(timeout: .now()) == .success else {
            queue.async { self.fail("Recording could not keep up with microphone input. Earlier audio was retained.") }
            return
        }
        do {
            let copy = try buffer.copied()
            queue.async {
                defer { self.micSlots.signal() }
                self.consume(copy, host: host, input: .microphone)
            }
        } catch {
            micSlots.signal()
            queue.async { self.fail(error.localizedDescription) }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        acceptSystem(sample, clock: stream.synchronizationClock)
    }

    /// ScreenCaptureKit delivers samples on queue; its optional media clock is converted to the host clock.
    func acceptSystem(_ sample: CMSampleBuffer, clock: CMClock?) {
        guard epoch != nil, !ended, failure == nil, sample.isValid, sample.dataReadiness == .ready,
              sample.numSamples > 0 else { return }
        do {
            let buffer = try Self.pcm(from: sample)
            var time = sample.presentationTimeStamp
            if let clock {
                time = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock())
            }
            let host = time.isNumeric ? time.seconds : Self.hostTime - buffer.durationSeconds
            consume(buffer, host: host, input: .system)
        } catch { fail(error.localizedDescription) }
    }

    static func pcm(from sample: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        guard let description = sample.formatDescription, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              asbd.pointee.mFormatID == kAudioFormatLinearPCM, let format = AVAudioFormat(streamDescription: asbd),
              sample.numSamples > 0, sample.numSamples <= Int(Int32.max),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples)) else {
            throw CaptureFailure("ScreenCaptureKit returned an unsupported audio format.")
        }
        buffer.frameLength = buffer.frameCapacity
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                                  into: buffer.mutableAudioBufferList)
        guard status == noErr else { throw CaptureFailure("Could not copy system audio (\(status)).") }
        return buffer
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async {
            if self.cutoff == nil { self.fail("System audio capture stopped. \(error.localizedDescription)") }
        }
    }

    func setCutoff(_ host: Double) { queue.async { self.cutoff = host } }

    func discardPendingPCM() { pcmFeed?.stopDelivery() }

    /// The tap receiver submits this on queue, returning its buffer to the pool after the write.
    func acceptTap(_ buffer: AVAudioPCMBuffer, host: Double) {
        consume(buffer, host: host, input: .system, pooled: true)
    }

    private func consume(_ buffer: AVAudioPCMBuffer, host: Double, input: AudioSource, pooled: Bool = false) {
        guard let epoch, !ended, failure == nil else { return }
        let time = host - epoch
        guard time.isFinite, time + buffer.durationSeconds > 0 else { return }
        if let cutoff {
            guard host < cutoff else { return }
            let frames = min(Double(buffer.frameLength), ((cutoff - host) * buffer.format.sampleRate).rounded())
            guard frames > 0 else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
        }
        guard host <= Self.hostTime + 1 else {
            fail("An input timestamp was outside the recording clock.")
            return
        }
        do {
            let track = input == .microphone ? microphone : system
            // A packet straddling Start must be trimmed for Speech as well as for the original.
            let firstFrame = max(0, Int((-time * buffer.format.sampleRate).rounded()))
            guard firstFrame < Int(buffer.frameLength) else { return }
            let chunk = firstFrame > 0 ? try buffer.copied(from: firstFrame) : buffer
            try track.append(chunk, at: max(0, time))
            if let pcmFeed, let progress = track.pcmProgress { pcmFeed.offer(progress) }
            if let captions, input == source || (input == .microphone && source == .mixed) {
                // Apple Speech may retain the buffer across a recognizer rotation.
                let speech = pooled && chunk === buffer ? try chunk.copied() : chunk
                captions.append(speech, at: max(0, time))
            }
            if let values = chunk.floatChannelData?[0] {
                var rms: Float = 0
                vDSP_rmsqv(values, vDSP_Stride(chunk.stride), &rms, vDSP_Length(chunk.frameLength))
                peak = max(peak, min(1, rms * 3))
            }
            if time - lastMeter >= 0.125 {
                onLevel(peak)
                lastMeter = time
                peak = 0
            }
        } catch { fail("Audio capture failed. \(error.localizedDescription)") }
    }

    func fail(_ message: String) {
        guard !ended, failure == nil else { return }
        failure = message
        onFailure(message)
    }

    /// Establish a cutoff before asynchronously shutting down devices; already queued audio drains first.
    func seal(at host: Double, discardPendingPCM: Bool = false) async -> CaptureResult {
        if discardPendingPCM { self.discardPendingPCM() }
        return await withCheckedContinuation { continuation in
            queue.async {
                self.ended = true
                let end = self.epoch.map { max(0, host - $0) }
                var assets = [AudioAsset]()
                for track in [self.microphone, self.system] {
                    if let end, self.failure == nil {
                        do { try track.pad(to: end) }
                        catch { self.failure = self.failure ?? error.localizedDescription }
                    }
                    if let pcmFeed = self.pcmFeed, let progress = track.pcmProgress { pcmFeed.offer(progress) }
                    if let asset = track.close() { assets.append(asset) }
                }
                let complete = {
                    // Snapshot the audio queue's state before an off-queue PCM completion can run.
                    let retained = assets
                    let captureError = self.failure
                    let segments = self.captions?.segments ?? []
                    let resume = { (pcmError: String?) in
                        continuation.resume(returning: CaptureResult(assets: retained, error: captureError,
                                                                     segments: segments, pcmError: pcmError))
                    }
                    if let feed = self.pcmFeed { feed.finish(resume) }
                    else { resume(nil) }
                }
                if let captions = self.captions { captions.finish(complete) }
                else { complete() }
            }
        }
    }
}
