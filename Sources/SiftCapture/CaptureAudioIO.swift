import Accelerate
import AVFoundation
import ScreenCaptureKit
import SiftCore
import os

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
    // UI transitions never wait for the disk writer. Each callback rechecks the host-time
    // boundaries on the writer queue, including buffers admitted before a pause.
    private let timeline = OSAllocatedUnfairLock(initialState: CaptureTimeline())
    private var latestInputEnd: [AudioSource: Double] = [:]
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
            timeline.withLock { $0.start(at: now) }
            return now
        }
    }

    func acceptMicrophone(_ buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        guard buffer.frameLength > 0 else { return }
        let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : Self.hostTime - buffer.durationSeconds
        guard acceptsPacket(at: host, duration: buffer.durationSeconds) else { return }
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
        let received = Self.hostTime
        let session = timeline.withLock { $0 }
        guard !ended, failure == nil, sample.isValid, sample.dataReadiness == .ready, sample.numSamples > 0,
              let latest = session.periods.last else { return }
        do {
            var time = sample.presentationTimeStamp
            if let clock {
                time = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock())
            }
            if !time.isNumeric {
                guard latest.end == nil else { return }
                // ScreenCaptureKit invokes this on the writer queue. Arrival time cannot distinguish
                // a backlogged paused buffer from a new one after Resume.
                guard session.periods.count == 1 else {
                    throw CaptureFailure("재개 후 시스템 오디오의 녹음 시각을 확인할 수 없어 녹음을 중단했습니다. 앞부분은 보존됩니다.")
                }
            } else if let description = sample.formatDescription,
                      let format = CMAudioFormatDescriptionGetStreamBasicDescription(description), format.pointee.mSampleRate > 0 {
                let duration = Double(sample.numSamples) / format.pointee.mSampleRate
                guard !session.overlapping(time.seconds, time.seconds + duration).isEmpty else { return }
            }
            let buffer = try Self.pcm(from: sample)
            let host = time.isNumeric ? time.seconds : received - buffer.durationSeconds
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
            if !self.timeline.withLock({ $0.stopped }) { self.fail("System audio capture stopped. \(error.localizedDescription)") }
        }
    }

    func setCutoff(_ host: Double) { timeline.withLock { $0.stop(at: host) } }

    @discardableResult
    func setPaused(_ paused: Bool, at host: Double) -> Double {
        let (elapsed, period) = timeline.withLock {
            $0.setPaused(paused, at: host)
            return ($0.elapsed(at: host), $0.periods.last?.start)
        }
        if paused, let period {
            queue.async {
                self.peak = 0
                self.captions?.closePeriod(period)
            }
        }
        return elapsed
    }

    func elapsed(at host: Double) -> Double { timeline.withLock { $0.elapsed(at: host) } }

    /// Avoid taking a producer buffer slot for audio entirely inside a pause.
    func acceptsPacket(at host: Double, duration: Double) -> Bool {
        timeline.withLock { !$0.overlapping(host, host + duration).isEmpty }
    }

    func discardPendingPCM() { pcmFeed?.stopDelivery() }

    /// The tap receiver submits this on queue, returning its buffer to the pool after the write.
    func acceptTap(_ buffer: AVAudioPCMBuffer, host: Double) {
        consume(buffer, host: host, input: .system, pooled: true)
    }

    private func consume(_ buffer: AVAudioPCMBuffer, host: Double, input: AudioSource, pooled: Bool = false) {
        guard !ended, failure == nil, host.isFinite else { return }
        let rate = buffer.format.sampleRate
        let end = host + buffer.durationSeconds
        // Inputs are independently ordered. Never send a duplicate, delayed packet to Speech.
        let previousEnd = latestInputEnd[input] ?? host
        guard end > previousEnd else { return }
        let start = previousEnd - host >= 0.001 ? previousEnd : host
        let periods = timeline.withLock { $0.overlapping(start, end) }
        guard !periods.isEmpty else { return }
        guard host <= Self.hostTime + 1 else {
            fail("An input timestamp was outside the recording clock.")
            return
        }
        do {
            for period in periods {
                let from = max(start, period.start)
                let to = min(end, period.end ?? end)
                let first = Int(((from - host) * rate).rounded())
                let limit = min(Int(buffer.frameLength), Int(((to - host) * rate).rounded()))
                guard first < limit else { continue }
                let whole = first == 0 && limit == Int(buffer.frameLength)
                let chunk = whole ? buffer : try buffer.copied(from: first, to: limit)
                let offset = period.offset + (from - period.start)
                try append(chunk, at: offset, period: period, input: input, pooled: pooled && whole)
                latestInputEnd[input] = to
            }
        } catch { fail("Audio capture failed. \(error.localizedDescription)") }
    }

    private func append(_ chunk: AVAudioPCMBuffer, at time: Double, period: CaptureTimeline.Period, input: AudioSource, pooled: Bool) throws {
        let track = input == .microphone ? microphone : system
        let firstInPeriod = (latestInputEnd[input] ?? period.start) <= period.start
        try track.append(chunk, at: time, alignExactly: firstInPeriod)
        if let pcmFeed, let progress = track.pcmProgress { pcmFeed.offer(progress) }
        if let captions, input == source || (input == .microphone && source == .mixed) {
            // Apple Speech may retain the buffer across a recognizer rotation.
            let speech = pooled ? try chunk.copied() : chunk
            captions.append(speech, at: time, period: period.start)
            if period.end != nil { captions.closePeriod(period.start) }
        }
        guard period.end == nil else { return }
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
    }

    func fail(_ message: String) {
        guard !ended, failure == nil else { return }
        failure = message
        onFailure(message)
    }

    /// Establish a cutoff before asynchronously shutting down devices; already queued audio drains first.
    func seal(at host: Double, discardPendingPCM: Bool = false) async -> CaptureResult {
        setCutoff(host)
        if discardPendingPCM { self.discardPendingPCM() }
        return await withCheckedContinuation { continuation in
            queue.async {
                self.ended = true
                let end = self.elapsed(at: host)
                var assets = [AudioAsset]()
                for track in [self.microphone, self.system] {
                    if self.failure == nil {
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
