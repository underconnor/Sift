import SwiftUI
import Combine
import AVFoundation
import UniformTypeIdentifiers
import SiftCore
import SiftCapture
import SiftTranscription
import SiftLocal
import SiftSummary
import SiftSpeakers
import CryptoKit

enum LibraryFilter: Hashable { case all, favorites, recent, category(UUID) }
enum DocumentTab: String, CaseIterable { case transcript = "전사", summary = "요약", notes = "메모", references = "자료", context = "용어 검토" }

@MainActor
final class WorkspaceModel: ObservableObject {
    static var hasActiveWork = false
    @Published var preferences = SiftPreferences() { didSet { preferencesDidChange() } }
    let hardwareProfile = HardwareProfile.current
    var preferencesRepository: SiftPreferencesRepository?
    var settingsActivated = false
    var settingsRefresh: Task<Void, Never>?
    var idleSleepActivity: NSObjectProtocol?
    private var recordingFinalizationStart: Double?
    private var recordingPreferences: SiftPreferences?
    var localTasks: [UUID: Task<Void, Never>] = [:]
    private(set) var localAI: LocalWorkspaceController!
    @Published var documents: [RecordingDocument] = []
    @Published var categories: [RecordingCategory] = []
    private(set) var documentNavigationID = UUID()
    @Published var selection: UUID? { didSet { if selection != oldValue { documentNavigationID = UUID(); stopPlayback(); transcriptSearch = "" } } }
    @Published var filter: LibraryFilter = .all
    @Published var search = ""
    @Published var transcriptSearch = ""
    @Published var tab: DocumentTab = .transcript { didSet { if tab != oldValue { documentNavigationID = UUID() } } }
    @Published var showRecordingSetup = false
    @Published var showCategorySetup = false
    @Published var showCloudConsent = false
    @Published private(set) var captureInterruption: String?
    @Published var errorMessage: String?
    @Published var activityMessage: String?
    @Published var busyRecordings: Set<UUID> = []
    @Published var referenceWork: Set<UUID> = []
    @Published var lastRecordedID: UUID?
    @Published var recordingID: UUID?
    let playback = PlaybackController()
    var playbackTime: Double { playback.time }
    var isPlaying: Bool { playback.isPlaying }
    var playbackDuration: Double { playback.duration }
    var playbackAssetID: UUID? { playback.assetID }
    @Published var defaultModel = UserDefaults.standard.string(forKey: "transcriptionModel") ?? "sift-dual-pass"
    @Published var language = UserDefaults.standard.string(forKey: "recordingLanguage") ?? "ko"
    @Published var source: AudioSource = .microphone
    @Published var liveCaptions = true
    @Published var useReferenceContext = false
    @Published var pendingCloudAction: CloudAction = .transcribe
    @Published var keyConfigured = false
    @Published var stoppingRecording = false
    @Published var startingRecording = false
    @Published private(set) var recordingNeedsSave = false
    private var recordingPreparation: Task<Void, Never>?

    private struct PendingRecordingResult {
        let assets: [AudioAsset]
        let duration: TimeInterval
        let segments: [TranscriptSegment]
        let failure: String?
    }
    private var pendingRecordingResult: PendingRecordingResult?

    var recordingStatus: String {
        if recordingNeedsSave { return "저장 대기" }
        if startingRecording && stoppingRecording { return "준비 취소 중…" }
        if stoppingRecording { return "저장 중…" }
        return startingRecording ? "입력 준비 중" : "녹음 중"
    }

    var recordingActionTitle: String {
        if recordingNeedsSave { return "저장 다시 시도" }
        if startingRecording { return stoppingRecording ? "준비 취소 중…" : "준비 취소" }
        if stoppingRecording { return "녹음 저장 중…" }
        return recordingID == nil ? "새 녹음" : "녹음 중지"
    }

    enum CloudAction { case transcribe, summarize }
    private struct ApprovedCloudRequest {
        let document: RecordingDocument
        let action: CloudAction
        let modelID: String
        let includeReferences: Bool
    }
    let capture: CaptureController
    private(set) var store: LibraryStore?
    private var subscriptions: Set<AnyCancellable> = []
    private var lastCheckpoint: Date = .distantPast
    private var pendingCloudID: UUID?
    private var cloudTasks: [UUID: Task<Void, Never>] = [:]
    private let apiKeyLoader: () throws -> String?

    private let captureAttention: @MainActor (Bool) -> Void

    private static func dockCaptureAttention() -> @MainActor (Bool) -> Void {
        var request: Int?
        return { visible in
            guard let app = NSApp else { return }
            app.dockTile.badgeLabel = visible ? "!" : nil
            if visible, !app.isActive {
                request = app.requestUserAttention(.informationalRequest)
            } else if let previous = request {
                app.cancelUserAttentionRequest(previous)
                request = nil
            }
        }
    }

    func dismissCaptureInterruption() {
        guard let message = captureInterruption else { return }
        captureInterruption = nil
        captureAttention(false)
        if errorMessage == message { errorMessage = nil }
    }

    init(library: LibraryStore? = nil, capture captureController: CaptureController? = nil, captureErrorEvents: AnyPublisher<String?, Never>? = nil,
         captureAttention: (@MainActor (Bool) -> Void)? = nil,
         apiKeyLoader: @escaping () throws -> String? = { try SecureKeyStore.load() }) {
        self.capture = captureController ?? CaptureController()
        self.captureAttention = captureAttention ?? Self.dockCaptureAttention()
        self.apiKeyLoader = apiKeyLoader
        do {
            let customRoot = ProcessInfo.processInfo.environment["SIFT_LIBRARY_PATH"].map { URL(fileURLWithPath: $0) }
            store = try library ?? LibraryStore(rootURL: customRoot)
            preferencesRepository = try SiftPreferencesRepository(rootURL: store?.rootURL)
            var defaults = SiftPreferences()
            if library == nil, let old = UserDefaults.standard.string(forKey: "recordingLanguage"),
               let value = LocalLanguage(rawValue: old) ?? (["ko,en", "en,ko"].contains(old) ? .mixed : nil) { defaults.language = value }
            preferences = try preferencesRepository?.load(defaults: defaults) ?? defaults
            try reload()
            if library == nil { Task { await recoverInterruptedWork() } }
        } catch { errorMessage = error.localizedDescription }
        localAI = LocalWorkspaceController(modelsDirectory: preferencesRepository?.modelsDirectoryURL)
        localAI.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        capture.$segments.dropFirst().sink { [weak self] segments in
            guard let self, let id = self.recordingID, self.recordingPreferences == nil else { return }
            self.patch(id: id, persist: Date().timeIntervalSince(self.lastCheckpoint) >= 4) {
                $0.segments = segments
                $0.duration = self.capture.elapsed
            }
        }.store(in: &subscriptions)
        capture.$elapsed.dropFirst().sink { [weak self] elapsed in
            guard let self, let id = self.recordingID else { return }
            if Date().timeIntervalSince(self.lastCheckpoint) >= 4 {
                self.patch(id: id) { $0.duration = elapsed }
            }
        }.store(in: &subscriptions)
        let failures = captureErrorEvents ?? capture.$errorMessage.eraseToAnyPublisher()
        failures.compactMap { $0 }.sink { [weak self] message in
            // Capture publishes input failures before it stops. Startup, export and
            // finalization errors have their own UI and do not mean an input was lost.
            guard let self, self.recordingID != nil, self.capture.isRecording,
                  self.captureInterruption == nil, !message.isEmpty else { return }
            self.captureInterruption = message
            self.captureAttention(true)
        }.store(in: &subscriptions)
        capture.$isRecording.removeDuplicates().dropFirst().sink { [weak self] active in
            guard let self, let id = self.recordingID else { return }
            if active {
                self.lastRecordedID = id
                self.dismissCaptureInterruption()
                return
            }
            guard !self.stoppingRecording else { return }
            Task { @MainActor in
                // Capture can stop itself after an input/device failure. Persist the retained originals.
                if !self.capture.isRecording && self.recordingID == id && !self.stoppingRecording {
                    await self.stopRecording()
                }
            }
        }.store(in: &subscriptions)
    }

    var selectedDocument: RecordingDocument? { documents.first { $0.id == selection } }
    var pendingCloudDocument: RecordingDocument? { documents.first { $0.id == pendingCloudID } }
    func effectiveModel(for document: RecordingDocument) -> String { document.modelID.isEmpty || document.modelID.hasPrefix("openai_whisper-") ? defaultModel : document.modelID }
    func isCloudProcessing(_ id: UUID) -> Bool { cloudTasks[id] != nil }

    enum QuitWork { case idle, recording, localProcessing, otherWork }

    var quitWork: QuitWork {
        if recordingID != nil || startingRecording || stoppingRecording || capture.isRecording || pendingRecordingResult != nil {
            return .recording
        }
        if !cloudTasks.isEmpty || !referenceWork.isEmpty || !busyRecordings.isSubset(of: localTasks.keys) {
            return .otherWork
        }
        return localTasks.isEmpty ? .idle : .localProcessing
    }

    func cancelLocalWorkForQuit(writer: DocumentTextWriter) async -> Bool {
        guard quitWork == .localProcessing || quitWork == .idle, writer.flushAll(model: self) else { return false }
        let tasks = Array(localTasks.values)
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        return quitWork == .idle && writer.flushAll(model: self)
    }

    func cancelPreparationForQuit(id: UUID, writer: DocumentTextWriter) async -> Bool {
        guard recordingID == id, startingRecording, !stoppingRecording, !capture.isRecording,
              writer.flushAll(model: self) else { return false }
        await stopRecording()
        return quitWork == .idle && writer.flushAll(model: self)
    }

    var visibleDocuments: [RecordingDocument] {
        documents.filter { document in
            let inFilter: Bool
            switch filter {
            case .all: inFilter = true
            case .favorites: inFilter = document.isFavorite
            case .recent: inFilter = document.createdAt > Date().addingTimeInterval(-7 * 86400)
            case .category(let id): inFilter = document.categoryID == id
            }
            guard inFilter else { return false }
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            return query.isEmpty || ([document.title, document.notes, document.summary] + document.tags + document.displaySegments.map(\.text)).contains { $0.localizedStandardContains(query) }
        }.sorted { $0.createdAt > $1.createdAt }
    }

    var filterTitle: String {
        switch filter {
        case .all: return "모든 녹음"
        case .favorites: return "즐겨찾기"
        case .recent: return "최근 7일"
        case .category(let id): return categories.first { $0.id == id }?.name ?? "카테고리"
        }
    }

    func reload() throws {
        guard let store else { return }
        let listing = try store.listWithWarnings()
        documents = listing.documents
        if !listing.warnings.isEmpty { errorMessage = "일부 녹음 문서를 읽지 못했습니다. 나머지 녹음은 사용할 수 있습니다.\n" + listing.warnings.prefix(3).joined(separator: "\n") }
        categories = try store.categories()
    }

    /// A moved manifest can return while an unsaved draft is still held in memory.
    /// Retry only an existing valid document; never recreate an externally deleted recording.
    func restoreDocumentForRetry(id: UUID) -> Bool {
        if documents.contains(where: { $0.id == id }) { return true }
        do {
            guard let store else { return false }
            documents.append(try store.load(id: id))
            return true
        } catch {
            errorMessage = "문서를 다시 열지 못했습니다. 원래 위치로 복원한 뒤 저장을 다시 시도해 주세요."
            return false
        }
    }

    @discardableResult
    func patch(id: UUID, persist: Bool = true, _ mutate: (inout RecordingDocument) -> Void) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return false }
        var current = documents[index]
        if persist {
            do {
                if let store {
                    // Only commit the fields this mutation owns against the latest stored revision.
                    // Live caption checkpoints include the current complete live buffer.
                    current = try store.update(id: id) { persisted in
                        if id == self.recordingID {
                            persisted.segments = current.segments
                            persisted.duration = current.duration
                        }
                        mutate(&persisted)
                    }
                }
                lastCheckpoint = Date()
            }
            catch {
                if id != recordingID && ((error as? LibraryError) == .missingRecording || (error as? POSIXError)?.code == .ENOENT) {
                    documents.removeAll { $0.id == id }
                    if selection == id { selection = nil; stopPlayback() }
                }
                errorMessage = "저장하지 못했습니다: \(error.localizedDescription)"
                return false
            }
        } else { mutate(&current); current.updatedAt = Date() }
        documents[index] = current
        return true
    }

    func startRecording(title: String) async {
        guard !startingRecording, !stoppingRecording, !capture.isRecording, recordingID == nil, let store else { return }
        startingRecording = true
        let preparation = Task { await prepareRecording(title: title, store: store) }
        recordingPreparation = preparation
        await withTaskCancellationHandler { await preparation.value } onCancel: { preparation.cancel() }
    }

    private func prepareRecording(title: String, store: LibraryStore) async {
        defer { startingRecording = false; recordingPreparation = nil }
        guard !Task.isCancelled else { return }
        for (id, task) in localTasks {
            task.cancel()
            patch(id: id) {
                if $0.pendingLocalFinalizationFrom == nil { $0.addTranscriptionWarning("새 녹음을 우선하기 위해 이전 AI 처리를 중단했습니다. 필요하면 다시 실행해 주세요.") }
            }
        }
        var requestedCapture = false
        do {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            var document = RecordingDocument(title: name.isEmpty ? "새 녹음 · \(Date().formatted(date: .abbreviated, time: .shortened))" : name)
            document.status = .recording
            let frozen = preferences
            recordingPreferences = frozen
            document.language = frozen.language.inferenceCode
            document.modelID = selectedLocalModel?.id ?? ""
            document.titleEditedByUser = !name.isEmpty
            if case .category(let id) = filter { document.categoryID = id }
            try store.save(document)
            documents.insert(document, at: 0)
            recordingID = document.id
            selection = document.id
            filter = .all
            tab = .transcript
            Self.hasActiveWork = true
            let id = document.id
            capture.onPCMChunk = localAI.begin(id: id, modelID: selectedLocalModel?.id, language: frozen.language.inferenceCode, source: frozen.captureSource) { [weak self] rows in
                guard let self, self.recordingID == id else { return }
                self.patch(id: id, persist: Date().timeIntervalSince(self.lastCheckpoint) >= 4) { $0.segments = rows }
            }
            idleSleepActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Sift recording")
            let directory = try store.directory(for: document.id)
            requestedCapture = true
            try await capture.start(directory: directory, source: frozen.captureSource, language: frozen.language.inferenceCode, liveCaptions: false)
            showRecordingSetup = false
        } catch {
            let message = error is CancellationError
                ? ["녹음 준비를 취소했습니다.", requestedCapture ? capture.errorMessage : nil].compactMap { $0 }.joined(separator: "\n")
                : error.localizedDescription
            localAI.abandon()
            capture.onPCMChunk = nil
            recordingPreferences = nil
            if let id = recordingID {
                let rows = documents.first { $0.id == id }?.segments ?? []
                finishRecording(assets: requestedCapture ? capture.retainedAssets : [], duration: requestedCapture ? capture.elapsed : 0,
                                segments: rows, failure: message)
            } else { errorMessage = message }
        }
    }

    func stopRecording() async {
        guard (recordingID != nil || recordingPreparation != nil), !stoppingRecording else { return }
        guard !startingRecording || recordingPreparation != nil else { return }
        stoppingRecording = true
        defer { stoppingRecording = false }
        if let preparation = recordingPreparation {
            preparation.cancel()
            await preparation.value
            // A completed startup may already have armed the inputs. Stop and seal that recording normally.
            guard recordingID != nil, pendingRecordingResult == nil else { return }
        }
        if let pending = pendingRecordingResult {
            finishRecording(assets: pending.assets, duration: pending.duration, segments: pending.segments, failure: pending.failure)
            return
        }
        let local = localAI.endLive()
        recordingFinalizationStart = local.finalizeFrom
        do {
            let assets = try await capture.stop(discardPendingPCM: true)
            capture.onPCMChunk = nil
            if capture.pcmStreamError != nil { recordingFinalizationStart = 0 }
            if let id = recordingID, let warning = local.warning ?? capture.pcmStreamError {
                patch(id: id) { $0.addTranscriptionWarning(warning) }
            }
            finishRecording(assets: assets, duration: capture.elapsed, segments: local.segments, failure: capture.errorMessage)
        } catch {
            capture.onPCMChunk = nil
            finishRecording(assets: capture.retainedAssets, duration: capture.elapsed, segments: local.segments, failure: error.localizedDescription)
        }
    }

    /// Keep the final capture result alive until its manifest is committed.
    /// A new recording must not reset the only remaining caption tail after an I/O failure.
    @discardableResult
    func finishRecording(assets: [AudioAsset], duration: TimeInterval, segments: [TranscriptSegment], failure: String?) -> Bool {
        guard let id = recordingID else { return false }
        pendingRecordingResult = PendingRecordingResult(assets: assets, duration: duration, segments: segments, failure: failure)
        activityMessage = nil
        let saved = patch(id: id) {
            $0.audioFiles = assets
            $0.duration = max($0.duration, duration, assets.map(\.duration).max() ?? 0)
            $0.segments = segments
            $0.status = failure == nil ? .ready : .failed
            $0.lastError = failure
            $0.pendingLocalFinalizationFrom = recordingFinalizationStart
        }
        guard saved else {
            recordingNeedsSave = true
            Self.hasActiveWork = true
            // Preserve patch's storage error, rather than replacing it with a capture error.
            return false
        }
        let completedPreferences = recordingPreferences
        let finalizeFrom = recordingFinalizationStart
        recordingFinalizationStart = nil
        recordingPreferences = nil
        releaseRecordingActivity()
        pendingRecordingResult = nil
        recordingNeedsSave = false
        recordingID = nil
        Self.hasActiveWork = !busyRecordings.isEmpty
        errorMessage = failure
        if failure == nil { activityMessage = "원본을 저장했습니다. 남은 전사를 정리합니다." }
        if let completedPreferences { finishLocalProcessing(id: id, preferences: completedPreferences, finalizeFrom: finalizeFrom) }
        return true
    }

    func addCategory(name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let category = RecordingCategory(name: name)
        do { try store?.saveCategories(categories + [category]); categories.append(category) }
        catch { errorMessage = error.localizedDescription }
    }

    func removeCategory(_ category: RecordingCategory) {
        let remaining = categories.filter { $0.id != category.id }
        do {
            try store?.saveCategories(remaining)
            categories = remaining
            for document in documents where document.categoryID == category.id { patch(id: document.id) { $0.categoryID = nil } }
            if filter == .category(category.id) { filter = .all }
        } catch { errorMessage = error.localizedDescription }
    }

    func deleteRecording(_ id: UUID) {
        guard id != recordingID, !busyRecordings.contains(id) else { return }
        do {
            try store?.delete(id: id)
            DocumentTextWriter.shared.discard(id)
            documents.removeAll { $0.id == id }
            if selection == id { selection = nil; stopPlayback() }
        } catch { errorMessage = error.localizedDescription }
    }

    func requestCloud(_ action: CloudAction) {
        guard let document = selectedDocument, document.id != recordingID, !busyRecordings.contains(document.id), document.status != .recording, document.status != .processing else { return }
        pendingCloudID = document.id
        pendingCloudAction = action
        useReferenceContext = false
        showCloudConsent = true
    }

    private func performCloudAction(_ approved: ApprovedCloudRequest) async {
        let document = approved.document
        let id = document.id
        guard id != recordingID, !busyRecordings.contains(id), documents.contains(where: { $0.id == id }), let store else { return }
        let key: String
        do {
            guard let savedKey = try apiKeyLoader(), !savedKey.isEmpty else {
                errorMessage = "설정에서 OpenAI API 키를 먼저 저장해 주세요. 키는 macOS 키체인에 보관됩니다."
                return
            }
            key = savedKey
        } catch { errorMessage = "키체인에서 API 키를 읽지 못했습니다: \(error.localizedDescription)"; return }
        busyRecordings.insert(id)
        Self.hasActiveWork = true
        let action = approved.action
        let effectiveModel = approved.modelID
        let mayIncludeContext = action == .summarize || effectiveModel != "gpt-4o-transcribe-diarize"
        let context = approved.includeReferences && mayIncludeContext ? String(document.attachments.map(\.extractedText).joined(separator: "\n\n").prefix(12000)) : ""
        defer {
            busyRecordings.remove(id)
            cloudTasks[id] = nil
            Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty
        }
        guard patch(id: id, { $0.status = .processing; $0.lastError = nil }) else { return }
        do {
            let service = TranscriptionService()
            switch action {
            case .transcribe:
                guard let audio = document.audioFiles.first(where: { $0.source == .mixed }) ?? document.audioFiles.first else {
                    throw SiftUIError.message("전사할 오디오가 없습니다.")
                }
                let url = try store.audioURL(recordingID: id, asset: audio)
                let configuration = TranscriptionConfiguration(modelID: effectiveModel, language: document.language, context: context, apiKey: key)
                let result = try await service.transcribeDetailed(audioURL: url, configuration: configuration)
                guard !result.segments.isEmpty || !result.contextualSegments.isEmpty else { throw SiftUIError.message("음성을 찾지 못했습니다. 원본은 보관되어 있습니다.") }
                // Load the latest in-memory document to preserve notes and metadata edited during upload.
                patch(id: id) {
                    $0.applyFinalTranscript(result.segments)
                    if !result.segments.isEmpty && !result.isPartial { $0.pendingLocalFinalizationFrom = nil }
                    $0.contextualSegments = result.contextualSegments
                    for warning in result.warnings { $0.addTranscriptionWarning(warning) }
                    $0.status = result.isPartial ? .failed : .ready
                    $0.lastError = result.isPartial ? "일부 구간만 처리되었습니다. 경고를 확인하고 필요한 경우 다시 실행하세요." : nil
                }
                activityMessage = result.isPartial ? nil : "고정밀 전사를 저장했습니다. 중요한 이름과 숫자는 원음과 함께 확인하세요."
            case .summarize:
                let summary = try await service.summarize(segments: document.displaySegments, context: context, apiKey: key)
                patch(id: id) { $0.summary = summary; $0.status = .ready; $0.lastError = nil }
                if selection == id { tab = .summary }
            }
        } catch {
            let message = Task.isCancelled ? "전사·요약 작업을 취소했습니다. 기존 녹음과 전사는 보관되어 있습니다." : error.localizedDescription
            patch(id: id) { $0.status = document.status == .ready ? .ready : .failed; $0.lastError = message }
            errorMessage = message
        }
    }

    @discardableResult
    func launchCloudAction() -> Task<Void, Never>? {
        guard let document = pendingCloudDocument, cloudTasks[document.id] == nil, !busyRecordings.contains(document.id) else { return nil }
        let id = document.id
        let approved = ApprovedCloudRequest(document: document, action: pendingCloudAction,
                                            modelID: effectiveModel(for: document), includeReferences: useReferenceContext)
        dismissCloudConsent()
        let task = Task {
            defer { self.cloudTasks[id] = nil }
            await self.performCloudAction(approved)
        }
        cloudTasks[id] = task
        return task
    }

    func dismissCloudConsent() { showCloudConsent = false; pendingCloudID = nil; useReferenceContext = false }

    func cancelCloudAction(id: UUID) { cloudTasks[id]?.cancel() }

    func recoverInterruptedWork() async {
        guard let store else { return }
        let interrupted = documents.filter { $0.status == .recording || $0.status == .processing }
        for document in interrupted {
            guard document.id != recordingID, !busyRecordings.contains(document.id) else { continue }
            do {
                var recovered = document.audioFiles
                if document.status == .recording {
                    for var candidate in try store.captureRecoveryCandidates(id: document.id) {
                        let url = try store.audioURL(recordingID: document.id, asset: candidate)
                        let asset = AVURLAsset(url: url)
                        if let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 {
                            candidate.duration = duration
                            recovered.append(candidate)
                        }
                    }
                    let originals = recovered.filter { $0.source == .microphone || $0.source == .system }
                    if !recovered.contains(where: { $0.source == .mixed }),
                       originals.contains(where: { $0.source == .microphone }), originals.contains(where: { $0.source == .system }) {
                        let urls = try originals.map { try store.audioURL(recordingID: document.id, asset: $0) }
                        let output = try store.directory(for: document.id).appendingPathComponent("mixed-\(UUID().uuidString).m4a")
                        do {
                            try await CaptureAudioExporter.export(tracks: urls, to: output)
                            let duration = try await AVURLAsset(url: output).load(.duration).seconds
                            recovered.insert(AudioAsset(relativePath: output.lastPathComponent, source: .mixed, duration: duration), at: 0)
                        } catch {
                            errorMessage = "원본 트랙은 복구했지만 혼합 파일을 만들지 못했습니다: \(error.localizedDescription)"
                        }
                    }
                }
                patch(id: document.id) {
                    $0.audioFiles = recovered
                    if document.status == .recording, !recovered.isEmpty { $0.pendingLocalFinalizationFrom = 0 }
                    $0.duration = max($0.duration, recovered.map(\.duration).max() ?? 0)
                    $0.status = recovered.isEmpty ? .failed : .ready
                    $0.lastError = document.status == .recording
                        ? (recovered.isEmpty ? "이전 녹음이 중단되었고 재생 가능한 오디오를 복구하지 못했습니다. 원본 폴더는 보존되어 있습니다." : "이전 녹음이 예기치 않게 중단되었습니다. 읽을 수 있는 오디오를 복구했습니다. 원본을 확인해 주세요.")
                        : "이전 전사·요약 작업이 중단되었습니다. 원본과 기존 전사는 보관되어 있으며 자동으로 다시 전송하지 않습니다."
                }
            } catch { errorMessage = "중단된 녹음 복구: \(error.localizedDescription)" }
        }
    }

    func importAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let store else { return }
        Task {
            var createdID: UUID?
            do {
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration).seconds
                guard duration.isFinite, duration > 0 else { throw SiftUIError.message("읽을 수 있는 오디오가 아닙니다.") }
                var document = RecordingDocument(title: url.deletingPathExtension().lastPathComponent)
                document.duration = duration
                document.status = .ready
                document.modelID = selectedLocalModel?.id ?? ""
                document.language = preferences.language.inferenceCode
                if case .category(let categoryID) = filter { document.categoryID = categoryID }
                let directory = try store.directory(for: document.id)
                createdID = document.id
                let ext = url.pathExtension.isEmpty ? "audio" : url.pathExtension.lowercased()
                let filename = "original.\(ext)"
                try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(filename))
                document.audioFiles = [AudioAsset(relativePath: filename, source: .imported, duration: duration)]
                try store.save(document)
                documents.insert(document, at: 0)
                selection = document.id
                filter = .all
            } catch {
                if let createdID { try? store.delete(id: createdID) }
                errorMessage = error.localizedDescription
            }
        }
    }

    func attachReferences() {
        guard let id = selection, let store else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.pdf, .plainText, UTType(filenameExtension: "md"), UTType(filenameExtension: "pptx")].compactMap { $0 }
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard !busyRecordings.contains(id) else { return }
        busyRecordings.insert(id)
        referenceWork.insert(id)
        Self.hasActiveWork = true
        Task {
            defer {
                busyRecordings.remove(id)
                referenceWork.remove(id)
                Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty
            }
            for url in urls {
                do {
                    let size = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                    guard size <= 30 * 1024 * 1024 else { throw SiftUIError.message("자료 파일은 30 MB 이하로 첨부해 주세요.") }
                    let text = try await Task.detached(priority: .utility) { try ReferenceExtractor.extract(url: url) }.value
                    let directory = try store.directory(for: id).appendingPathComponent("references", isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let filename = UUID().uuidString + "." + url.pathExtension
                    try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(filename))
                    let reference = ReferenceAttachment(filename: url.lastPathComponent, relativePath: "references/" + filename, extractedText: text)
                    patch(id: id) { $0.attachments.append(reference) }
                } catch { errorMessage = "\(url.lastPathComponent): \(error.localizedDescription)" }
            }
            if selection == id { tab = .references }
        }
    }

    func selectAudio(_ asset: AudioAsset, document: RecordingDocument) {
        guard let store else { return }
        do {
            try playback.load(url: store.audioURL(recordingID: document.id, asset: asset), assetID: asset.id)
        } catch { errorMessage = error.localizedDescription }
    }

    func play(document: RecordingDocument, at time: Double? = nil) {
        if playback.assetID == nil || !document.audioFiles.contains(where: { $0.id == playbackAssetID }) {
            guard let asset = document.audioFiles.first(where: { $0.source == .mixed }) ?? document.audioFiles.first else { return }
            selectAudio(asset, document: document)
        }
        playback.toggle(at: time)
    }

    func seek(_ time: Double) {
        if playback.assetID == nil, let document = selectedDocument,
           let asset = document.audioFiles.first(where: { $0.source == .mixed }) ?? document.audioFiles.first {
            selectAudio(asset, document: document)
        }
        playback.seek(time)
    }
    func stopPlayback() { playback.stop() }

    func revealRecording(_ document: RecordingDocument) {
        if let url = try? store?.directory(for: document.id) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func exportTranscript(_ document: RecordingDocument) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = document.title + ".md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let transcript = document.exportTranscript()
        let text = "# \(document.title)\n\n\(document.summary)\n\n## 전사\n\n\(transcript)\n\n## 메모\n\n\(document.notes)\n"
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { errorMessage = error.localizedDescription }
    }
}

enum SiftUIError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}
