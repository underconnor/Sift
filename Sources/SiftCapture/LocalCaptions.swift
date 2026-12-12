import AVFoundation
import SiftCore
import Speech

struct CaptionTimeline {
    private(set) var segments = [TranscriptSegment]()
    private var current = UUID()
    private var offset = 0.0

    mutating func begin(at seconds: Double) -> UUID {
        current = UUID()
        offset = seconds
        return current
    }

    mutating func update(id: UUID, text: String, start: Double, end: Double, final: Bool) {
        guard current == id, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let segment = TranscriptSegment(id: id, start: offset + max(0, start), end: offset + max(0, start, end),
                                        text: text, isFinal: final, origin: .live)
        if segments.last?.id == id { segments[segments.count - 1] = segment }
        else { segments.append(segment) }
    }
}

struct CaptionEvent {
    var text: String
    var start: Double
    var end: Double
    var isFinal: Bool
    var error: NSError?
}

protocol SpeechWindow: AnyObject {
    func append(_ buffer: AVAudioPCMBuffer)
    func endAudio()
    func cancel()
}

final class AppleSpeechWindow: SpeechWindow {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let task: SFSpeechRecognitionTask

    init(recognizer: SFSpeechRecognizer, callback: @escaping (CaptionEvent) -> Void) throws {
        guard recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw CaptureFailure("On-device speech recognition is unavailable for this language.")
        }
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        task = recognizer.recognitionTask(with: request) { result, error in
            let speech = result?.bestTranscription
            let last = speech?.segments.last
            callback(CaptionEvent(text: speech?.formattedString ?? "", start: speech?.segments.first?.timestamp ?? 0,
                                  end: (last?.timestamp ?? 0) + (last?.duration ?? 0),
                                  isFinal: result?.isFinal ?? false, error: error as NSError?))
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
    func endAudio() { request.endAudio() }
    func cancel() { task.cancel() }
}

/// Owned by the audio queue. One Apple task at a time, including when draining a window.
final class LocalCaptions {
    typealias MakeWindow = (@escaping (CaptionEvent) -> Void) throws -> SpeechWindow
    private let queue: DispatchQueue
    private let makeWindow: MakeWindow
    private let update: ([TranscriptSegment]) -> Void
    private let warn: (String) -> Void
    private var timeline = CaptionTimeline()
    private var window: SpeechWindow?
    private var id: UUID?
    private var windowStart = 0.0
    private var windowPeriod = 0.0
    private var closedThrough = -Double.infinity
    private var lastEnd = 0.0
    private var receivedText = false
    private var fastFailures = 0
    private var disabled = false
    private var draining = false
    private var stopped = false
    private var pending = [(buffer: AVAudioPCMBuffer, time: Double, period: Double)]()
    private var finished: (() -> Void)?
    var segments: [TranscriptSegment] { timeline.segments }

    init(queue: DispatchQueue, makeWindow: @escaping MakeWindow, update: @escaping ([TranscriptSegment]) -> Void,
         warn: @escaping (String) -> Void) {
        self.queue = queue
        self.makeWindow = makeWindow
        self.update = update
        self.warn = warn
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: Double, period: Double = 0) {
        guard !stopped else { return }
        offer(buffer, at: time, period: period)
    }

    private func offer(_ buffer: AVAudioPCMBuffer, at time: Double, period: Double) {
        guard !disabled else { return }
        if window != nil, !draining, period != windowPeriod || time - windowStart >= 50 || time - lastEnd > 0.25 {
            endWindow()
        }
        if draining {
            pending.append((buffer, time, period))
            // Bound queued audio even if callbacks are delayed while a device supplies very small packets.
            if pending.count >= 128 || time - (pending.first?.time ?? time) >= 1.5 { retire() }
            return
        }
        if window == nil {
            windowPeriod = period
            let generation = timeline.begin(at: time)
            id = generation
            windowStart = time
            receivedText = false
            do {
                window = try makeWindow { [weak self, queue] event in
                    queue.async { [weak self] in self?.receive(event, generation: generation) }
                }
            } catch {
                disabled = true
                warn("Local captions unavailable. \(error.localizedDescription)")
                return
            }
        }
        lastEnd = time + buffer.durationSeconds
        window?.append(buffer)
    }

    private func receive(_ event: CaptionEvent, generation: UUID) {
        guard id == generation, window != nil else { return }
        if !event.text.isEmpty {
            receivedText = true
            fastFailures = 0
            let end = event.end > 0 ? event.end : lastEnd - windowStart
            timeline.update(id: generation, text: event.text, start: event.start, end: end, final: event.isFinal)
            update(timeline.segments)
        }
        guard event.isFinal || event.error != nil else { return }
        if let error = event.error, !draining {
            if error.domain == "kAFAssistantErrorDomain", error.code == 1110 {
                fastFailures = 0
                retire()
                return
            }
            fastFailures = !receivedText && lastEnd - windowStart < 3 ? fastFailures + 1 : 0
            if fastFailures >= 3 {
                disabled = true
                warn("Local captions stopped after repeated recognition failures. \(error.localizedDescription)")
            } else {
                warn("Local caption recognition was interrupted. Retrying on the next audio. \(error.localizedDescription)")
            }
        }
        retire()
    }

    /// Packets already queued behind a draining recognizer must also flush on pause.
    func closePeriod(_ period: Double) {
        closedThrough = max(period, closedThrough)
        if windowPeriod <= closedThrough { endWindow() }
    }

    func endWindow() {
        guard let window, !draining, let generation = id else { return }
        draining = true
        window.endAudio()
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.id == generation, self.draining else { return }
            self.retire()
        }
    }

    private func retire() {
        id = nil
        window?.cancel()
        window = nil
        draining = false
        let buffered = pending
        pending.removeAll(keepingCapacity: true)
        for packet in buffered { offer(packet.buffer, at: packet.time, period: packet.period) }
        if windowPeriod <= closedThrough { endWindow() }
        if stopped { finishIfReady() }
    }

    func finish(_ completion: @escaping () -> Void) {
        stopped = true
        finished = completion
        finishIfReady()
    }

    private func finishIfReady() {
        if window != nil { endWindow() }
        else {
            let completion = finished
            finished = nil
            completion?()
        }
    }
}
