import AVFoundation
import Combine
import ScreenCaptureKit
import SiftCore
import Speech

@MainActor
public final class CaptureController: ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var elapsed: Double = 0
    @Published public private(set) var level: Float = 0
    @Published public private(set) var segments: [TranscriptSegment] = []
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var captionStatus = "실시간 자막 꺼짐"
    @Published public private(set) var retainedAssets: [AudioAsset] = []

    private var io: CaptureAudioIO?
    private var generation = UUID()
    private var startup: Task<Void, Error>?
    private var finishing: Task<[AudioAsset], Error>?
    private var stopFailure: String?
    private var engine: AVAudioEngine?
    private var engineObserver: NSObjectProtocol?
    private var stream: SCStream?
    private var streamStarted = false
    private var timer: Timer?
    private var epoch: Double?
    private let microphoneAccess: () async throws -> Void

    public init() { microphoneAccess = Self.requireMicrophone }

    init(microphoneAccess: @escaping () async throws -> Void) { self.microphoneAccess = microphoneAccess }

    public func start(directory: URL, source: AudioSource, language: String, liveCaptions: Bool) async throws {
        guard startup == nil, io == nil, finishing == nil else {
            throw CaptureFailure("다른 녹음을 시작하거나 저장하는 중입니다.")
        }
        let task = Task { try await prepare(directory: directory, source: source, language: language, liveCaptions: liveCaptions) }
        startup = task
        defer { startup = nil }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func prepare(directory: URL, source: AudioSource, language: String, liveCaptions: Bool) async throws {
        generation = UUID()
        let token = generation
        elapsed = 0
        level = 0
        segments = []
        errorMessage = nil
        retainedAssets = []
        stopFailure = nil
        captionStatus = "실시간 자막 꺼짐"
        do {
            try Task.checkCancellation()
            guard source != .imported else { throw CaptureFailure("가져온 파일은 실시간 녹음 입력으로 사용할 수 없습니다.") }
            let wantsMic = source == .microphone || source == .mixed
            let wantsSystem = source == .system || source == .mixed
            if wantsMic { try await microphoneAccess() }
            try Task.checkCancellation()
            let display = wantsSystem ? try await Self.systemDisplay() : nil
            try Task.checkCancellation()
            let recognizer = liveCaptions ? await localRecognizer(language: language, source: source) : nil
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let pipeline = CaptureAudioIO(directory: directory, source: source, onLevel: { [weak self] value in
                DispatchQueue.main.async {
                    guard let self, self.generation == token, self.isRecording else { return }
                    self.level = value
                }
            }, onFailure: { [weak self] message in
                DispatchQueue.main.async {
                    guard let self, self.generation == token, self.io != nil else { return }
                    self.errorMessage = message
                    if self.isRecording { Task { _ = try? await self.stop() } }
                }
            })
            io = pipeline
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
            if let display {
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
            try Task.checkCancellation()
            if wantsMic { try startMicrophone(pipeline) }
            try Task.checkCancellation()
            let startTime = try pipeline.arm()
            epoch = startTime
            isRecording = true
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isRecording, self.generation == token else { return }
                    self.elapsed = max(0, CaptureAudioIO.hostTime - startTime)
                }
            }
            timer.tolerance = 0.05
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } catch {
            _ = await haltInputs()
            if let io {
                let result = await io.seal(at: CaptureAudioIO.hostTime)
                generation = UUID()
                retainedAssets = result.assets
                segments = result.segments
            }
            io = nil
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
            throw error
        }
    }

    public func stop() async throws -> [AudioAsset] {
        if let finishing { return try await finishing.value }
        if let startup {
            startup.cancel()
            do { try await startup.value }
            catch is CancellationError { return retainedAssets }
            if let finishing { return try await finishing.value }
        }
        guard let io else {
            if let stopFailure { throw CaptureFailure(stopFailure) }
            return retainedAssets
        }
        let cutoff = CaptureAudioIO.hostTime
        if let epoch { elapsed = max(0, cutoff - epoch) }
        timer?.invalidate()
        timer = nil
        isRecording = false
        level = 0
        io.setCutoff(cutoff)
        let task = Task { @MainActor in
            defer { self.io = nil; self.epoch = nil; self.finishing = nil }
            let shutdownError = await self.haltInputs()
            let result = await io.seal(at: cutoff)
            self.generation = UUID()
            self.segments = result.segments
            let originals = result.assets
            self.retainedAssets = originals
            do {
                let expected = io.source == .mixed ? 2 : 1
                var assets = originals
                if originals.count == 2, io.source == .mixed {
                    let urls = originals.map { io.directory.appendingPathComponent($0.relativePath) }
                    let output = AlignedTrack.availableURL(directory: io.directory, name: "mixed", ext: "m4a")
                    try await CaptureAudioExporter.export(tracks: urls, to: output)
                    let mix = AudioAsset(relativePath: output.lastPathComponent, source: .mixed,
                                         duration: originals.map(\.duration).max() ?? 0)
                    assets.insert(mix, at: 0)
                    self.retainedAssets = assets
                }
                if let failure = result.error ?? shutdownError { throw CaptureFailure(failure) }
                guard originals.count == expected else {
                    throw CaptureFailure("선택한 입력에서 오디오 샘플을 받지 못했습니다. 입력 장치, 재생 상태와 녹음 권한을 확인해 주세요.")
                }
                return assets
            } catch {
                self.errorMessage = error.localizedDescription
                self.stopFailure = error.localizedDescription
                throw error
            }
        }
        finishing = task
        return try await task.value
    }

    private func startMicrophone(_ pipeline: CaptureAudioIO) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureFailure("사용 가능한 마이크가 없습니다.") }
        try format.requireWritablePCM()
        input.installTap(onBus: 0, bufferSize: 2_048, format: nil) { @Sendable buffer, time in
            pipeline.acceptMicrophone(buffer, time: time)
        }
        self.engine = engine
        engine.prepare()
        try engine.start()
        engineObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                               object: engine, queue: nil) { _ in
            pipeline.queue.async { pipeline.fail("마이크 구성이 변경되어 녹음이 중단되었습니다. 입력 장치를 확인해 주세요.") }
        }
    }

    private func haltInputs() async -> String? {
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        if let engine { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        engine = nil
        let stream = self.stream
        self.stream = nil
        let shouldStop = streamStarted
        streamStarted = false
        if let stream {
            defer { if let io { try? stream.removeStreamOutput(io, type: .audio) } }
            if shouldStop {
                do { try await stream.stopCapture() }
                catch { return error.localizedDescription }
            }
        }
        return nil
    }

    private static func requireMicrophone() async throws {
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
            throw CaptureFailure("시스템 설정의 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹음에서 Sift 권한을 확인해 주세요. \(error.localizedDescription)")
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
