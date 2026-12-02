import Foundation

public enum LocalSpeakerError: String, LocalizedError, Codable, Sendable {
    case unsupported, modelMissing, downloadFailed, integrityFailed, helperMissing
    case unreadableAudio, audioTooLarge, inferenceFailed, invalidOutput

    public var errorDescription: String? {
        switch self {
        case .unsupported: return "로컬 화자 분리는 Apple Silicon과 macOS 15 이상에서 사용할 수 있습니다."
        case .modelMissing: return "설정에서 화자 분리 모델을 다운로드해 주세요."
        case .downloadFailed: return "화자 분리 모델을 다운로드하지 못했습니다. 네트워크 연결을 확인해 주세요."
        case .integrityFailed: return "화자 분리 모델 파일을 검증하지 못했습니다. 다시 다운로드해 주세요."
        case .helperMissing: return "앱에서 화자 분리 도구를 찾을 수 없습니다."
        case .unreadableAudio: return "화자 분리에 사용할 오디오를 읽을 수 없습니다."
        case .audioTooLarge: return "이 녹음은 현재 기기에서 한 번에 화자를 분석할 수 있는 크기를 넘습니다."
        case .inferenceFailed: return "로컬 화자 분석을 완료하지 못했습니다."
        case .invalidOutput: return "화자 분리 도구의 응답을 읽을 수 없습니다."
        }
    }
}

public struct LocalSpeakerService: Sendable {
    public static let modelRevision = "556fc52a13327837688f02289457cded017802e9"
    public static let downloadBytes = SpeakerModelFile.all.reduce(Int64(0)) { $0 + Int64($1.bytes) }
    public static let attribution = """
    SpeakerKit Core ML by Argmax, based on pyannote speaker diarization and WeSpeaker.
    Unmodified weights downloaded from https://huggingface.co/argmaxinc/speakerkit-coreml/tree/556fc52a13327837688f02289457cded017802e9
    Models licensed under CC BY 4.0: https://creativecommons.org/licenses/by/4.0/
    SpeakerKit Swift framework © Argmax, Inc. MIT license: https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/LICENSE
    """

    public static var isSupported: Bool {
        #if arch(arm64)
        if #available(macOS 15, *) { return true }
        #endif
        return false
    }

    public let modelDirectory: URL
    private let helperURL: URL?

    public init(modelDirectory: URL? = nil, helperURL: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.modelDirectory = modelDirectory ?? support.appendingPathComponent("Sift/Models/Speakers/\(Self.modelRevision)", isDirectory: true)
        self.helperURL = helperURL
    }

    /// Verifies the fixed manifest; callers can cache this result in their observable model.
    public var isInstalled: Bool { SpeakerModelFile.all.allSatisfy(modelFileIsValid) }

    private func modelFileIsValid(_ file: SpeakerModelFile) -> Bool {
        let url = modelDirectory.appendingPathComponent(file.path)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == file.bytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return file.matches(data)
    }

    /// The only network-enabled path. Per-file verified atomic writes make interruption,
    /// retry and simultaneous installers safe. Download requests contain only fixed asset names.
    public func install(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard Self.isSupported else { throw LocalSpeakerError.unsupported }
        let base = URL(string: "https://huggingface.co/argmaxinc/speakerkit-coreml/resolve/\(Self.modelRevision)/")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var completed: Int64 = 0
        progress(0)
        for file in SpeakerModelFile.all {
            try Task.checkCancellation()
            if !modelFileIsValid(file) {
                let (temporaryURL, response) = try await session.download(from: base.appendingPathComponent(file.path))
                defer { try? FileManager.default.removeItem(at: temporaryURL) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LocalSpeakerError.downloadFailed }
                let size = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard size == file.bytes else { throw LocalSpeakerError.integrityFailed }
                let data = try Data(contentsOf: temporaryURL, options: .mappedIfSafe)
                guard file.matches(data) else { throw LocalSpeakerError.integrityFailed }
                try Task.checkCancellation()
                let target = modelDirectory.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            }
            completed += Int64(file.bytes)
            progress(Double(completed) / Double(Self.downloadBytes))
        }
        try Self.attribution.write(to: modelDirectory.appendingPathComponent("ATTRIBUTION.txt"), atomically: true, encoding: .utf8)
    }

    /// Run against one complete session-aligned mix (or a true single-track recording).
    /// Speaker numbers are scoped to the returned analysis.
    public func diarize(audioURL: URL) async throws -> [SpeakerInterval] {
        try Task.checkCancellation()
        guard Self.isSupported else { throw LocalSpeakerError.unsupported }
        guard isInstalled else { throw LocalSpeakerError.modelMissing }
        let bundle = Bundle.main
        let bundled = bundle.bundleURL.appendingPathComponent("Contents/Helpers/sift-speakers")
        let sibling = bundle.executableURL?.deletingLastPathComponent().appendingPathComponent("sift-speakers")
        guard let executable = (helperURL.map { [$0] } ?? [bundled, sibling].compactMap { $0 })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw LocalSpeakerError.helperMissing }
        return try await SpeakerHelperProcess.run(executable: executable, model: modelDirectory, audio: audioURL)
    }
}
