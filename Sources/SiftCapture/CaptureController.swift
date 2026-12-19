import AVFoundation
import Combine
import ScreenCaptureKit
import SiftCore
import Speech

@MainActor
public final class CaptureController: ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var isPaused = false
    @Published public private(set) var elapsed: Double = 0
    @Published public private(set) var level: Float = 0
    @Published public private(set) var segments: [TranscriptSegment] = []
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var captionStatus = "실시간 자막 꺼짐"
    @Published public private(set) var retainedAssets: [AudioAsset] = []
    @Published public private(set) var pcmStreamError: String?
    @Published public private(set) var pcmStreamLagging = false
    /// Set before each start. Chunks arrive on a serial background queue; return promptly.
    public var onPCMChunk: (@Sendable (CapturedAudioChunk) -> Void)?

    private var io: CaptureAudioIO?
    private var generation = UUID()
    private var startup: Task<Void, Error>?
    private var finishing: Task<[AudioAsset], Error>?
    private var mixing: Task<Void, Error>?
    private var skipsMix = false
    private var stopFailure: String?
    private let microphone: MicrophoneInput
    private var microphoneStarted = false
    private var systemTap: SystemAudioTap?
    private var usesSystemTap = false
    private var stream: SCStream?
    private var streamStarted = false
    private(set) var timer: Timer?
    private let microphoneAuthorization: MicrophoneAuthorization

    private let makeSystemTap: () -> SystemAudioTap

    public convenience init() {
        self.init(microphoneAccess: Self.requireMicrophone)
    }

    init(microphoneAccess: @escaping @MainActor () async throws -> Void,
         microphonePermissionTimeout: Duration = .seconds(60), microphone: MicrophoneInput = MicrophoneInput(),
         makeSystemTap: @escaping () -> SystemAudioTap = { SystemAudioTap() }) {
        microphoneAuthorization = MicrophoneAuthorization(timeout: microphonePermissionTimeout, requestAccess: microphoneAccess)
        self.microphone = microphone
        self.makeSystemTap = makeSystemTap
    }

    public func start(directory: URL, source: AudioSource, language: String, liveCaptions: Bool) async throws {
        guard startup == nil, io == nil, finishing == nil else {
            throw CaptureFailure("다른 녹음을 시작하거나 저장하는 중입니다.")
        }
        let handler = onPCMChunk
        onPCMChunk = nil
        let task = Task {
            defer { startup = nil }
            try await prepare(directory: directory, source: source, language: language, liveCaptions: liveCaptions, handler: handler)
        }
        startup = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func prepare(directory: URL, source: AudioSource, language: String, liveCaptions: Bool,
                         handler: LocalPCMFeed.Handler?) async throws {
        generation = UUID()
        let token = generation
        elapsed = 0
        level = 0
        segments = []
        errorMessage = nil
        pcmStreamError = nil
        pcmStreamLagging = false
        retainedAssets = []
        stopFailure = nil
        captionStatus = "실시간 자막 꺼짐"
        usesSystemTap = source == .system || source == .mixed
        if usesSystemTap, let cleanupError = await releaseSystemTap() {
            errorMessage = cleanupError
            throw CaptureFailure(cleanupError)
        }
        var preparingIO: CaptureAudioIO?
        do {
            try Task.checkCancellation()
            guard source != .imported else { throw CaptureFailure("가져온 파일은 실시간 녹음 입력으로 사용할 수 없습니다.") }
            let wantsMic = source == .microphone || source == .mixed
            let wantsSystem = source == .system || source == .mixed
            if wantsMic { try await microphoneAuthorization.wait() }
            try Task.checkCancellation()
            let recognizer = liveCaptions ? await localRecognizer(language: language, source: source) : nil
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let pipeline = CaptureAudioIO(directory: directory, source: source, onLevel: { [weak self] value in
                DispatchQueue.main.async {
                    guard let self, self.generation == token, self.isRecording, !self.isPaused else { return }
                    self.level = value
                }
            }, onFailure: { [weak self] message in
                DispatchQueue.main.async {
                    guard let self, self.generation == token, self.io != nil else { return }
                    self.errorMessage = message
                    if self.isRecording { Task { _ = try? await self.stop() } }
                }
            }, onPCMChunk: handler, onPCMError: { [weak self] message in
                DispatchQueue.main.async { if self?.generation == token { self?.pcmStreamError = message } }
            }, onPCMLag: { [weak self] lagging in
                if self?.generation == token { self?.pcmStreamLagging = lagging }
            })
            preparingIO = pipeline
            if let recognizer {
                let activeCaptionStatus = captionStatus
                pipeline.installCaptions(LocalCaptions(queue: pipeline.queue, makeWindow: { callback in
                    try AppleSpeechWindow(recognizer: recognizer, callback: callback)
                }, update: { [weak self] values in
                    DispatchQueue.main.async {
                        if self?.generation == token {
                            self?.segments = values
                            self?.captionStatus = activeCaptionStatus
                        }
                    }
                }, warn: { [weak self] message in
                    DispatchQueue.main.async { if self?.generation == token { self?.captionStatus = message } }
                }))
            }
            if wantsSystem { try await startSystemAudio(pipeline) }
            try Task.checkCancellation()
            if wantsMic {
                try await microphone.start(pipeline)
                microphoneStarted = true
            }
            try Task.checkCancellation()
            _ = try arm(pipeline)
        } catch {
            let cleanupError = await haltInputs(preparingIO)
            if let io = preparingIO {
                let result = await io.seal(at: CaptureAudioIO.hostTime)
                generation = UUID()
                retainedAssets = result.assets
                segments = result.segments
                pcmStreamError = result.pcmError
                pcmStreamLagging = false
            }
            io = nil
            if let cleanupError {
                let message = [error.localizedDescription, cleanupError].joined(separator: "\n")
                errorMessage = message
                if error is CancellationError { throw error }
                throw CaptureFailure(message)
            }
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
            throw error
        }
    }

    /// Begin the shared clock after the selected input producers are ready.
    func arm(_ pipeline: CaptureAudioIO) throws -> Double {
        let startTime = try pipeline.arm()
        skipsMix = false
        io = pipeline
        usesSystemTap = pipeline.source == .system || pipeline.source == .mixed
        elapsed = 0
        isPaused = false
        isRecording = true
        startElapsedTimer()
        return startTime
    }

    private func startElapsedTimer() {
        guard timer == nil else { return }
        let token = generation
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.isRecording, !self.isPaused, self.generation == token, let io = self.io else {
                    timer.invalidate()
                    return
                }
                self.elapsed = io.elapsed(at: CaptureAudioIO.hostTime)
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopElapsedTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// Keep input devices attached while excluding paused audio from originals and live recognition.
    public func pause() {
        guard isRecording, !isPaused, let io else { return }
        stopElapsedTimer()
        elapsed = io.setPaused(true, at: CaptureAudioIO.hostTime)
        isPaused = true
        level = 0
    }

    public func resume() {
        guard isRecording, isPaused, let io else { return }
        io.setPaused(false, at: CaptureAudioIO.hostTime)
        isPaused = false
        startElapsedTimer()
    }

    /// Fast stop returns the closed originals, skipping unread preview frames and AAC export.
    /// Invalidate the consumer's recording token first since an admitted callback can still return.
    public func stop(discardPendingPCM: Bool = false) async throws -> [AudioAsset] {
        if discardPendingPCM {
            io?.discardPendingPCM()
            skipsMix = true
            if let mixing {
                // Originals and device shutdown have already been verified. A concurrent legacy
                // exporter owns its temporary file and can unwind without delaying a new recording.
                mixing.cancel()
                self.mixing = nil
                io = nil
                finishing = nil
                return retainedAssets
            }
        }
        if let finishing { return try await finishing.value }
        if let startup {
            startup.cancel()
            do { try await startup.value }
            catch is CancellationError { return retainedAssets }
            if let finishing { return try await finishing.value }
        }
        guard let io else {
            if usesSystemTap, let cleanupError = await releaseSystemTap() {
                errorMessage = cleanupError
                throw CaptureFailure(cleanupError)
            }
            if let stopFailure { throw CaptureFailure(stopFailure) }
            return retainedAssets
        }
        let cutoff = CaptureAudioIO.hostTime
        io.setCutoff(cutoff)
        elapsed = io.elapsed(at: cutoff)
        stopElapsedTimer()
        isRecording = false
        isPaused = false
        level = 0
        let task = Task { @MainActor in
            defer {
                if self.io === io {
                    self.mixing = nil
                    self.io = nil
                    self.finishing = nil
                }
            }
            let shutdownError = await self.haltInputs(io)
            let result = await io.seal(at: cutoff, discardPendingPCM: discardPendingPCM)
            self.generation = UUID()
            self.segments = result.segments
            self.pcmStreamError = result.pcmError
            self.pcmStreamLagging = false
            let originals = result.assets
            self.retainedAssets = originals
            do {
                let expected = io.source == .mixed ? 2 : 1
                let failures = [result.error, shutdownError].compactMap { $0 }
                if !failures.isEmpty { throw CaptureFailure(failures.joined(separator: "\n")) }
                guard originals.count == expected else {
                    throw CaptureFailure("선택한 입력에서 오디오 샘플을 받지 못했습니다. 입력 장치, 재생 상태와 녹음 권한을 확인해 주세요.")
                }
                guard io.source == .mixed, !self.skipsMix else { return originals }
                let urls = originals.map { io.directory.appendingPathComponent($0.relativePath) }
                let output = AlignedTrack.availableURL(directory: io.directory, name: "mixed", ext: "m4a")
                let mixTask = Task { try await CaptureAudioExporter.export(tracks: urls, to: output) }
                self.mixing = mixTask
                try await mixTask.value
                guard self.io === io else {
                    // Export finished just before a fast caller detached this session.
                    try? FileManager.default.removeItem(at: output)
                    return originals
                }
                let mix = AudioAsset(relativePath: output.lastPathComponent, source: .mixed,
                                     duration: originals.map(\.duration).max() ?? 0)
                self.retainedAssets = [mix] + originals
                return self.retainedAssets
            } catch {
                if self.io !== io { return originals }
                self.errorMessage = error.localizedDescription
                self.stopFailure = error.localizedDescription
                throw error
            }
        }
        finishing = task
        return try await task.value
    }

    private func startSystemAudio(_ pipeline: CaptureAudioIO) async throws {
        if #available(macOS 14.4, *) {
            let tap = makeSystemTap()
            systemTap = tap
            try await tap.start(pipeline)
            return
        }
        let display = try await Self.systemDisplay()
        try Task.checkCancellation()
        let configuration = SCStreamConfiguration()
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: pipeline)
        self.stream = stream
        try stream.addStreamOutput(pipeline, type: .audio, sampleHandlerQueue: pipeline.queue)
        try await stream.startCapture()
        streamStarted = true
    }

    private func haltInputs(_ pipeline: CaptureAudioIO?) async -> String? {
        var failures: [String] = []
        if microphoneStarted {
            microphoneStarted = false
            if let message = await microphone.stop() { failures.append(message) }
        }
        if let message = await haltSystemInput(pipeline) { failures.append(message) }
        return failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    private func haltSystemInput(_ pipeline: CaptureAudioIO?) async -> String? {
        if usesSystemTap, systemTap != nil { return await releaseSystemTap() }
        let stream = self.stream
        self.stream = nil
        let shouldStop = streamStarted
        streamStarted = false
        if let stream {
            defer { if let pipeline { try? stream.removeStreamOutput(pipeline, type: .audio) } }
            if shouldStop {
                do { try await stream.stopCapture() }
                catch { return error.localizedDescription }
            }
        }
        return nil
    }

    /// Keep ownership on a HAL cleanup failure so a later stop or start can retry.
    private func releaseSystemTap() async -> String? {
        guard let tap = systemTap else { return nil }
        let error = await tap.stop()
        if error == nil, systemTap === tap { systemTap = nil }
        return error
    }

    private nonisolated static func requireMicrophone() async throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .authorized { return }
        if status == .notDetermined, await AVCaptureDevice.requestAccess(for: .audio) { return }
        throw CaptureFailure("시스템 설정의 개인정보 보호 및 보안 > 마이크에서 Sift에 녹음 권한을 허용해 주세요.")
    }

    private static func systemDisplay() async throws -> SCDisplay {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            if let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first {
                return display
            }
        } catch {
            throw CaptureFailure("macOS 14.0–14.3에서 시스템 소리를 녹음하려면 시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹음에서 Sift의 화면 및 오디오 권한을 허용해 주세요. \(error.localizedDescription)")
        }
        throw CaptureFailure("시스템 오디오를 녹음할 디스플레이를 찾지 못했습니다.")
    }

    private func localRecognizer(language: String, source: AudioSource) async -> SFSpeechRecognizer? {
        let languages = language.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let requested = (languages.first ?? "").replacingOccurrences(of: "_", with: "-")
        let identifier: String
        switch requested.lowercased() {
        case "ko": identifier = "ko-KR"
        case "en": identifier = "en-US"
        case "auto", "": identifier = Locale.current.identifier
        default: identifier = requested
        }
        let locale = Locale(identifier: identifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.locale.language.languageCode == locale.language.languageCode,
              recognizer.supportsOnDeviceRecognition else {
            captionStatus = "\(identifier) 기기 내 음성 인식을 사용할 수 없어 자막 없이 녹음합니다."
            return nil
        }
        let status = SFSpeechRecognizer.authorizationStatus() == .notDetermined
            ? await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            } : SFSpeechRecognizer.authorizationStatus()
        guard status == .authorized, recognizer.isAvailable else {
            captionStatus = "기기 내 음성 인식 또는 권한을 사용할 수 없어 자막 없이 녹음합니다. 시스템 설정에서 음성 인식 권한을 확인해 주세요."
            return nil
        }
        let input = source == .system ? "시스템 오디오" : (source == .mixed ? "마이크만" : "마이크")
        let actualLocale = recognizer.locale.identifier.replacingOccurrences(of: "_", with: "-")
        let languageScope = languages.count > 1 ? "\(actualLocale)만" : actualLocale
        captionStatus = "기기 내 자막 · \(input) · \(languageScope)"
        return recognizer
    }
}
