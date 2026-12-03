import Foundation
import SiftCore
import WhisperKit

public actor LocalTranscriptionEngine {
    private let store: LocalModelStore
    private var downloading = Set<String>()
    private var invalidModels = Set<String>()
    private var resident: (id: String, model: LocalWhisperRuntime)?
    private var loading: (id: String, token: UUID, canMarkInvalid: Bool, task: Task<LocalWhisperRuntime, Error>)?

    public init(modelsDirectory: URL? = nil) { store = LocalModelStore(directory: modelsDirectory) }

    public func isInstalled(modelID: String) -> Bool {
        !invalidModels.contains(modelID) && store.installed(modelID)
    }

    public func download(modelID: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard downloading.insert(modelID).inserted else { throw LocalSpeechError.busy }
        defer { downloading.remove(modelID) }
        try await store.install(modelID, progress: progress)
        invalidModels.remove(modelID)
        // A load started before repair can still report an error about the old files.
        if loading?.id == modelID { loading?.canMarkInvalid = false }
    }

    public func prepare(modelID: String) async throws { _ = try await runtime(modelID) }

    public func makeSession(modelID: String, language: String, context: String = "") async throws -> LocalCaptionSession {
        let language = try Self.language(language)
        let model = try await runtime(modelID)
        let activity = try LocalSpeechActivity()
        return LocalCaptionSession(activity: activity) { samples in
            try await model.decode(samples, language: language, context: context)
        }
    }

    /// Manual recovery may include sounds the classifier rejected. The caller chooses this per file job.
    public func transcribeFile(audioURL: URL, modelID: String, language: String, context: String = "",
                               startTime: Double = 0, useSpeechDetection: Bool = true) async throws -> [TranscriptSegment] {
        let language = try Self.language(language)
        let model = try await runtime(modelID)
        return try await LocalFileTranscript.transcribe(
            audioURL, startTime: startTime, useSpeechDetection: useSpeechDetection
        ) { samples, offset, align in
            try await model.alignedFileSpan(samples, language: language, context: context, offset: offset, alignWords: align)
        }
    }

    static func language(_ value: String) throws -> String? {
        let tag = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if tag.isEmpty || tag == "auto" { return nil }
        let code = String(tag.prefix { $0 != "-" && $0 != "_" })
        guard let selection = LocalLanguage(rawValue: code), selection.inferenceCode != "auto",
              Constants.languageCodes.contains(code) else { throw LocalSpeechError.unsupportedLanguage }
        return code
    }

    private func runtime(_ id: String) async throws -> LocalWhisperRuntime {
        guard LocalAssetList.catalog[id] != nil else { throw LocalSpeechError.unknownModel }
        while true {
            try Task.checkCancellation()
            guard !invalidModels.contains(id) else { throw LocalSpeechError.invalidModel }
            if let resident, resident.id == id { return resident.model }
            if loading == nil {
                guard store.installed(id) else { throw LocalSpeechError.notInstalled }
                resident = nil
                let store = store
                loading = (id, UUID(), true, Task.detached(priority: .userInitiated) {
                    let folder = try store.validate(id)
                    return try await LocalWhisperRuntime(folder: folder)
                })
            }
            guard let pending = loading else { continue }
            let outcome = await pending.task.result
            if loading?.token == pending.token {
                if loading?.canMarkInvalid == true, case .failure(LocalSpeechError.invalidModel) = outcome {
                    invalidModels.insert(pending.id)
                }
                loading = nil
                if case let .success(loaded) = outcome { resident = (pending.id, loaded) }
            }
            try Task.checkCancellation()
            if pending.id == id { return try outcome.get() }
        }
    }
}
