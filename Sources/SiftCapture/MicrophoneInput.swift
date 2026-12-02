import AVFoundation

/// The factory and the returned teardown always run on the same serial device queue.
final class MicrophoneInput: @unchecked Sendable {
    typealias Open = (CaptureAudioIO, () throws -> Void) throws -> () -> Void

    private let calls = AudioDeviceCall(label: "Sift.capture.microphone-control",
                                        busyMessage: "이전 마이크 요청이 아직 macOS에서 응답하지 않았습니다. 잠시 후 다시 시도해 주세요.")
    private let startupTimeout: DispatchTimeInterval
    private let open: Open
    private var stopInput: (() -> Void)?

    init(startupTimeout: DispatchTimeInterval = .seconds(15), open: @escaping Open = openDevice) {
        self.startupTimeout = startupTimeout
        self.open = open
    }

    deinit {
        if let stopInput { calls.queue.async { stopInput() } }
    }

    func start(_ pipeline: CaptureAudioIO) async throws {
        try await calls.perform(timeout: startupTimeout,
                                message: "마이크 입력 준비 시간이 초과되었습니다. 입력 장치를 확인한 후 다시 시도해 주세요.") { [self] check in
            stopInput = try open(pipeline, check)
        } rollbackIfLate: { [self] in release() }
    }

    func stop() async -> String? {
        do {
            // Cleanup must still run when the startup task was cancelled just after acquisition.
            try await calls.perform(timeout: .seconds(3), message: "macOS가 마이크 해제 요청에 응답하지 않았습니다.",
                                    cancellable: false, operation: { [self] _ in release() },
                                    rollbackIfLate: { [self] in release() })
            return nil
        } catch { return error.localizedDescription }
    }

    private func release() {
        stopInput?()
        stopInput = nil
    }

    private static func openDevice(_ pipeline: CaptureAudioIO, check: () throws -> Void) throws -> () -> Void {
        let engine = AVAudioEngine()
        try check()
        let input = engine.inputNode
        try check()
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureFailure("사용 가능한 마이크가 없습니다.") }
        try format.requireWritablePCM()
        try check()
        input.installTap(onBus: 0, bufferSize: 2_048, format: nil) { @Sendable buffer, time in
            pipeline.acceptMicrophone(buffer, time: time)
        }
        do {
            try check()
            engine.prepare()
            try check()
            try engine.start()
        } catch {
            engine.stop()
            input.removeTap(onBus: 0)
            throw error
        }
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                              object: engine, queue: nil) { _ in
            pipeline.queue.async { pipeline.fail("마이크 구성이 변경되어 녹음이 중단되었습니다. 입력 장치를 확인해 주세요.") }
        }
        return {
            NotificationCenter.default.removeObserver(observer)
            engine.stop()
            input.removeTap(onBus: 0)
        }
    }
}

/// macOS owns an outstanding permission prompt. A new recording can wait on the same
/// decision after the previous recording cancelled or timed out.
@MainActor
final class MicrophoneAuthorization {
    private let requestAccess: @MainActor () async throws -> Void
    private let timeout: Duration
    private var requesting = false
    private var reply: AsyncThrowingStream<Void, Error>.Continuation?

    init(timeout: Duration, requestAccess: @escaping @MainActor () async throws -> Void) {
        self.timeout = timeout
        self.requestAccess = requestAccess
    }

    func wait() async throws {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        reply = continuation
        if !requesting {
            requesting = true
            Task { [weak self, requestAccess] in
                do {
                    try await requestAccess()
                    self?.reply?.finish()
                } catch { self?.reply?.finish(throwing: error) }
                self?.requesting = false
            }
        }
        let timer = Task { [timeout] in
            try await Task.sleep(for: timeout)
            continuation.finish(throwing: CaptureFailure("마이크 권한 확인 시간이 초과되었습니다. macOS의 권한 요청을 확인한 후 다시 시도해 주세요."))
        }
        defer {
            timer.cancel()
            reply = nil
        }
        for try await _ in stream {}
        try Task.checkCancellation()
    }
}
