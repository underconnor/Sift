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
    @Published var preferences = SiftPreferences() { didSet { if !restoringPreferences { preferencesDidChange(previous: oldValue) } } }
    var restoringPreferences = false
    @Published var preferenceLoadStatus: PreferenceLoadStatus = .unavailable
    let hardwareProfile = HardwareProfile.current
    var preferencesRepository: SiftPreferencesRepository?
    var settingsActivated = false
    var settingsRefresh: Task<Void, Never>?
    var idleSleepActivity: NSObjectProtocol?
    private var recordingFinalizationStart: Double?
    private var recordingPreferences: SiftPreferences?
    var localTasks: [UUID: Task<Void, Never>] = [:]
    private(set) var localAI: LocalWorkspaceController!
    var sidebarCache: (collapsed: Set<UUID>, rows: [SidebarRow])?
    private var textMatches: [UUID: Bool] = [:]
    @Published var documents: [RecordingDocument] = [] {
        didSet { sidebarCache = nil; textMatches = [:] }
    }
    @Published var categories: [RecordingCategory] = [] {
        didSet { categoryTree = CategoryTree(categories); sidebarCache = nil }
    }
    private(set) var categoryTree = CategoryTree([])
    private(set) var documentNavigationID = UUID()
    @Published var selection: UUID? { didSet { if selection != oldValue { documentNavigationID = UUID(); stopPlayback(); transcriptSearch = "" } } }
    @Published var filter: LibraryFilter = .all { didSet { sidebarCache = nil } }
    @Published var search = "" { didSet { sidebarCache = nil; textMatches = [:] } }
    @Published var transcriptSearch = ""
    @Published var showCommandSearch = false
    @Published var transcriptEditorID: UUID?
    @Published var searchIndexStatistics: SearchIndexStatistics?
    @Published var searchIndexProgress: Double?
    @Published var searchIndexMessage: String?
    @Published var searchContentRevision = 0
    var searchIndex: LibrarySearchIndex?
    var searchIndexOperation: Task<Void, Never>?
    var searchIndexOperationID = UUID()
    var searchIndexUpdateTask: Task<Void, Never>?
    var searchIndexDirtyIDs: Set<UUID> = []
    var searchIndexDeletedIDs: Set<UUID> = []
    @Published var cloudUsage: CloudUsageSnapshot?
    @Published var cloudUsageError: String?
    @Published var cloudUsageRefreshing = false
    var cloudUsageRefreshID = UUID()
    var cloudUsageRefreshTask: Task<Void, Never>?
    @Published var tab: DocumentTab = .transcript { didSet { if tab != oldValue { documentNavigationID = UUID() } } }
    @Published var showRecordingSetup = false
    @Published var showCloudConsent = false
    var summaryQueue: [SummaryRequest] = []
    @Published var summarizing = [UUID: SummaryStyle]()
    var runAPISummary: (CloudInferenceService, ApprovedCloudRequest, String) async throws -> (summary: String, generatedTitle: String?, warnings: [String]) = { service, job, key in
        let output = try await service.summarize(recordingID: job.document.id, presetID: job.preset.id,
            segments: job.document.displaySegments, context: job.context, speakerLanguage: job.speakerLanguage,
            apiKey: key, style: job.style)
        return (output.summary, output.generatedTitle, output.warnings)
    }
    @Published private(set) var captureInterruption: String?
    @Published var errorMessage: String?
    @Published var activityMessage: String?
    @Published var busyRecordings: Set<UUID> = []
    @Published var importingAudio = false
    @Published var referenceWork: Set<UUID> = []
    @Published var lastRecordedID: UUID?
    @Published var recordingID: UUID? {
        didSet { if recordingID != oldValue { cancelCheckpoint() } }
    }
    let playback = PlaybackController()
    var playbackTime: Double { playback.time }
    var isPlaying: Bool { playback.isPlaying }
    var playbackDuration: Double { playback.duration }
    var playbackAssetID: UUID? { playback.assetID }
    var defaultModel: String {
        get { preferences.cloud.transcriptionPresetID }
        set { preferences.cloud.transcriptionPresetID = newValue }
    }
    @Published var language = UserDefaults.standard.string(forKey: "recordingLanguage") ?? "ko"
    @Published var source: AudioSource = .microphone
    @Published var liveCaptions = true
    @Published var useReferenceContext = false
    @Published var pendingCloudPresetID = "gpt-transcribe"
    @Published var pendingCloudSaves: [UUID: PendingCloudSave] = [:]
    var pendingCloudTitles: [UUID: String] = [:]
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
        if recordingNeedsSave { return preferences.interfaceLanguage.text("저장 대기", "Waiting to save") }
        if startingRecording && stoppingRecording { return preferences.interfaceLanguage.text("준비 취소 중…", "Cancelling preparation…") }
        if stoppingRecording { return preferences.interfaceLanguage.text("저장 중…", "Saving…") }
        if capture.isPaused { return preferences.interfaceLanguage.text("일시정지", "Paused") }
        return startingRecording ? preferences.interfaceLanguage.text("입력 준비 중", "Preparing input") : preferences.interfaceLanguage.text("녹음 중", "Recording")
    }

    var recordingActionTitle: String {
        if recordingNeedsSave { return preferences.interfaceLanguage.text("저장 다시 시도", "Retry saving") }
        if startingRecording { return stoppingRecording ? preferences.interfaceLanguage.text("준비 취소 중…", "Cancelling preparation…") : preferences.interfaceLanguage.text("준비 취소", "Cancel preparation") }
        if stoppingRecording { return preferences.interfaceLanguage.text("녹음 저장 중…", "Saving recording…") }
        return recordingID == nil ? preferences.interfaceLanguage.text("새 녹음", "New recording") : preferences.interfaceLanguage.text("녹음 중지", "Stop recording")
    }

    enum CloudAction { case transcribe, summarize }
    let capture: CaptureController
    private(set) var store: LibraryStore?
    private var subscriptions: Set<AnyCancellable> = []
    private var checkpointTask: Task<Void, Never>?
    private var queuedCheckpoint: (snapshot: CaptureCheckpoint, time: ContinuousClock.Instant)?
    private var lastCaptureAttempt: (id: UUID, time: ContinuousClock.Instant, failed: Bool)?
    var pendingCloudID: UUID?
    var cloudTasks: [UUID: Task<Void, Never>] = [:]
    let providerKeyLoader: (CloudProvider) throws -> String?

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
         apiKeyLoader: @escaping () throws -> String? = { try SecureKeyStore.load() },
         providerKeyLoader: ((CloudProvider) throws -> String?)? = nil) {
        self.capture = captureController ?? CaptureController()
        self.captureAttention = captureAttention ?? Self.dockCaptureAttention()
        self.providerKeyLoader = providerKeyLoader ?? { provider in
            provider == .openAI ? try apiKeyLoader() : try SecureKeyStore.load(provider: provider)
        }
        do {
            let customRoot = ProcessInfo.processInfo.environment["SIFT_LIBRARY_PATH"].map { URL(fileURLWithPath: $0) }
            store = try library ?? LibraryStore(rootURL: customRoot)
            if let store { searchIndex = LibrarySearchIndex(rootURL: store.rootURL) }
            let repository = try SiftPreferencesRepository(rootURL: store?.rootURL)
            preferencesRepository = repository
            var defaults = SiftPreferences()
            if library == nil, let old = UserDefaults.standard.string(forKey: "recordingLanguage"),
               let value = LocalLanguage(rawValue: old) ?? (["ko,en", "en,ko"].contains(old) ? .mixed : nil) { defaults.language = value }
            do {
                let loaded = try repository.loadWithStatus(defaults: defaults)
                preferenceLoadStatus = loaded.status
                preferences = loaded.status.isUsable ? loaded.preferences : .recoveryDefaults
            } catch {
                preferences = .recoveryDefaults
                errorMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage)
            }
            try reload()
            if library == nil { Task { await recoverInterruptedWork() } }
        } catch {
            if !preferenceLoadStatus.isUsable { preferences = .recoveryDefaults }
            errorMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage)
        }
        localAI = LocalWorkspaceController(modelsDirectory: preferencesRepository?.modelsDirectoryURL)
        localAI.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        capture.$segments.dropFirst().sink { [weak self] segments in
            guard let self, let id = self.recordingID, self.recordingPreferences == nil else { return }
            self.checkpointRecording(id, elapsed: self.capture.elapsed, segments: segments)
        }.store(in: &subscriptions)
        capture.$elapsed.dropFirst().sink { [weak self] elapsed in
            guard let self, let id = self.recordingID else { return }
            self.checkpointRecording(id, elapsed: elapsed)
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
        // Tie the sleep assertion to the input clock, not the lifetime of a window,
        // the permission dialog, a paused capture or the pending result on disk.
        capture.$isRecording.combineLatest(capture.$isPaused)
            .map { $0 && !$1 }.removeDuplicates()
            .sink { [weak self] active in
                guard let self else { return }
                if active, self.recordingID != nil, self.idleSleepActivity == nil {
                    self.idleSleepActivity = ProcessInfo.processInfo.beginActivity(
                        options: [.userInitiated, .idleSystemSleepDisabled], reason: "Sift recording")
                } else if !active {
                    self.releaseRecordingActivity()
                }
            }.store(in: &subscriptions)
        capture.$isPaused.removeDuplicates().dropFirst().sink { [weak self] paused in
            guard paused, let self, self.capture.isRecording, let id = self.recordingID else { return }
            // The elapsed timer is now off, so it cannot trigger the next save.
            self.checkpointRecording(id, elapsed: self.capture.elapsed, flush: true)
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
    func effectiveModel(for document: RecordingDocument) -> String { CloudCatalog.preset(id: document.modelID)?.kind == .transcription ? document.modelID : defaultModel }
    func isCloudProcessing(_ id: UUID) -> Bool { cloudTasks[id] != nil }

    enum QuitWork { case idle, recording, localProcessing, otherWork }

    var quitWork: QuitWork {
        if recordingID != nil || startingRecording || stoppingRecording || capture.isRecording || pendingRecordingResult != nil {
            return .recording
        }
        if !cloudTasks.isEmpty || !pendingCloudSaves.isEmpty || !referenceWork.isEmpty || !busyRecordings.isSubset(of: localTasks.keys) {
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
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchingFolders = query.isEmpty ? Set<UUID>() : categoryTree.matchingFolders(query)
        let subtree: Set<UUID>? = if case .category(let id) = filter { categoryTree.subtree(id) } else { nil }
        return documents.filter { document in
            let inFilter: Bool
            switch filter {
            case .all: inFilter = true
            case .favorites: inFilter = document.isFavorite
            case .recent: inFilter = document.createdAt > Date().addingTimeInterval(-7 * 86400)
            case .category: inFilter = document.categoryID.map { subtree?.contains($0) == true } ?? false
            }
            guard inFilter else { return false }
            if query.isEmpty || document.categoryID.map(matchingFolders.contains) == true { return true }
            if let match = textMatches[document.id] { return match }
            let match = ([document.title, document.notes, document.summary] + document.tags)
                .contains { $0.localizedStandardContains(query) }
                || document.displaySegments.contains { $0.text.localizedStandardContains(query) }
            textMatches[document.id] = match
            return match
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
            scheduleSearchIndexUpdate(id: id)
            return true
        } catch {
            errorMessage = preferences.interfaceLanguage.text("문서를 다시 열지 못했습니다. 원래 위치로 복원한 뒤 저장을 다시 시도해 주세요.", "Could not reopen the document. Restore its original location and retry saving.")
            return false
        }
    }

    @discardableResult
    func patch(id: UUID, persist: Bool = true, _ mutate: (inout RecordingDocument) throws -> Void) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return false }
        var current = documents[index]
        if persist {
            // An explicit edit/final save already commits the current live buffer.
            if id == recordingID { cancelCheckpoint() }
            do {
                if let store {
                    // Only commit the fields this mutation owns against the latest stored revision.
                    // Live caption checkpoints include the current complete live buffer.
                    current = try store.update(id: id) { persisted in
                        if id == self.recordingID {
                            persisted.segments = current.segments
                            persisted.duration = current.duration
                        }
                        try mutate(&persisted)
                    }
                }
            }
            catch {
                if id != recordingID && ((error as? LibraryError) == .missingRecording || (error as? POSIXError)?.code == .ENOENT) {
                    documents.removeAll { $0.id == id }
                    scheduleSearchIndexDeletion(id: id)
                    if selection == id { selection = nil; stopPlayback() }
                }
                errorMessage = preferences.interfaceLanguage.text("저장하지 못했습니다: ", "Could not save: ") + error.localizedDescription
                return false
            }
        } else {
            do { try mutate(&current); current.updatedAt = Date() }
            catch { errorMessage = error.localizedDescription; return false }
        }
        documents[index] = current
        scheduleSearchIndexUpdate(id: id)
        return true
    }

    private func cancelCheckpoint() {
        checkpointTask?.cancel()
        checkpointTask = nil
        queuedCheckpoint = nil
    }

    /// Keep the preview current even if a disk write is slow or fails. Only
    /// the latest due snapshot waits behind the one already being written.
    @discardableResult
    func checkpointRecording(_ id: UUID, elapsed: TimeInterval, segments: [TranscriptSegment]? = nil,
                             flush: Bool = false, now: ContinuousClock.Instant = .now) -> Task<Void, Never>? {
        guard recordingID == id, pendingRecordingResult == nil,
              let index = documents.firstIndex(where: { $0.id == id }) else { return nil }
        let due = lastCaptureAttempt.map { $0.id != id || now - $0.time >= .seconds(4) } ?? true
        let pauseTail = flush || (capture.isPaused && segments != nil)
        let shouldWrite = due || (pauseTail && lastCaptureAttempt?.failed != true)
        guard shouldWrite || segments != nil else { return nil }
        var current = documents[index]
        current.duration = max(current.duration, elapsed, queuedCheckpoint?.snapshot.duration ?? 0)
        current.updatedAt = Date()
        if let segments { current.segments = segments }
        // Only the status clock needs each elapsed tick during a storage stall.
        if checkpointTask == nil || segments != nil || flush {
            updateLiveRow(current, at: index, textChanged: segments != nil)
        }
        guard shouldWrite || queuedCheckpoint != nil, let store else { return nil }
        let snapshot = CaptureCheckpoint(id: id, duration: current.duration, segments: current.segments)
        if let checkpointTask {
            queuedCheckpoint = (snapshot, now)
            return checkpointTask
        }
        lastCaptureAttempt = (id, now, false)
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.writeCheckpoints(startingWith: snapshot, store: store)
        }
        checkpointTask = task
        return task
    }

    private func writeCheckpoints(startingWith first: CaptureCheckpoint, store: LibraryStore) async {
        var snapshot = first
        defer {
            // A cancelled task can resume after a new writer took its place.
            if !Task.isCancelled { checkpointTask = nil; queuedCheckpoint = nil }
        }
        while !Task.isCancelled {
            do {
                try await snapshot.save(in: store)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, recordingID == first.id else { return }
                let latest = queuedCheckpoint?.time ?? lastCaptureAttempt?.time ?? .now
                lastCaptureAttempt = (first.id, max(.now, latest), true)
                errorMessage = preferences.interfaceLanguage.text("저장하지 못했습니다: ", "Could not save: ")
                    + error.localizedDescription
                return
            }
            guard !Task.isCancelled, let next = queuedCheckpoint else { return }
            queuedCheckpoint = nil
            snapshot = next.snapshot
            lastCaptureAttempt = (first.id, max(.now, next.time), false)
        }
    }

    private func updateLiveRow(_ document: RecordingDocument, at index: Int, textChanged: Bool) {
        // A partial transcript can change one search result, never another
        // recording's match or the order of the unfiltered outline.
        var rows = sidebarCache
        let matches = textMatches
        documents[index] = document
        textMatches = matches
        if textChanged {
            textMatches[document.id] = nil
            scheduleSearchIndexUpdate(id: document.id)
            if !search.isEmpty { return }
        }
        if let position = rows?.rows.firstIndex(where: { $0.id == .recording(document.id) }) {
            rows?.rows[position].document = document
        }
        sidebarCache = rows
    }

    func startRecording(title: String) async {
        guard transcriptEditorID == nil, !startingRecording, !stoppingRecording, !capture.isRecording, recordingID == nil, let store else { return }
        stopPlayback()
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
            let date = Date().formatted(.dateTime.year().month().day().hour().minute().locale(preferences.interfaceLanguage.locale))
            var document = RecordingDocument(title: name.isEmpty ? preferences.interfaceLanguage.text("새 녹음 · \(date)", "New recording · \(date)") : name)
            document.status = .recording
            let frozen = preferences
            recordingPreferences = frozen
            document.language = frozen.language.inferenceCode
            document.modelID = selectedLocalModel?.id ?? ""
            document.titleEditedByUser = !name.isEmpty
            if case .category(let id) = filter { document.categoryID = id }
            try store.save(document)
            documents.insert(document, at: 0)
            scheduleSearchIndexUpdate(id: document.id)
            recordingID = document.id
            selection = document.id
            filter = .all
            tab = .transcript
            Self.hasActiveWork = true
            let id = document.id
            capture.onPCMChunk = localAI.begin(id: id, modelID: selectedLocalModel?.id, language: frozen.language.inferenceCode, source: frozen.captureSource) { [weak self] rows in
                guard let self, self.recordingID == id else { return }
                self.checkpointRecording(id, elapsed: self.capture.elapsed, segments: rows)
            }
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
        // Inputs have stopped. A pending disk retry still guards quit, but must not keep the Mac awake.
        releaseRecordingActivity()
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
        pendingRecordingResult = nil
        recordingNeedsSave = false
        recordingID = nil
        scheduleSearchIndexUpdate(id: id)
        Self.hasActiveWork = !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
        errorMessage = failure
        if failure == nil { activityMessage = preferences.interfaceLanguage.text("원본을 저장했습니다. 남은 전사를 정리합니다.", "Original audio saved. Finishing the remaining transcript.") }
        if let completedPreferences { finishLocalProcessing(id: id, preferences: completedPreferences, finalizeFrom: finalizeFrom) }
        return true
    }

    func deleteRecording(_ id: UUID) {
        guard id != recordingID, !busyRecordings.contains(id) else { return }
        do {
            try store?.delete(id: id)
            DocumentTextWriter.shared.discard(id)
            documents.removeAll { $0.id == id }
            pendingCloudSaves[id] = nil
            pendingCloudTitles[id] = nil
            scheduleSearchIndexDeletion(id: id)
            if selection == id { selection = nil; stopPlayback() }
        } catch { errorMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage) }
    }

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

    func attachReferences() {
        guard transcriptEditorID == nil, let id = selection, let store else { return }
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
                Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
                runQueuedSummaries()
            }
            for url in urls {
                do {
                    let size = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                    guard size <= 30 * 1024 * 1024 else { throw SiftUIError.message(preferences.interfaceLanguage.text("자료 파일은 30 MB 이하로 첨부해 주세요.", "Attachments must be 30 MB or smaller.")) }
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

    var playbackAllowed: Bool {
        recordingID == nil && !startingRecording && !stoppingRecording && !capture.isRecording
    }

    func selectAudio(_ asset: AudioAsset, document: RecordingDocument) {
        guard playbackAllowed, let store else { return }
        do {
            try playback.load(url: store.audioURL(recordingID: document.id, asset: asset), assetID: asset.id)
        } catch { errorMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage) }
    }

    func play(document: RecordingDocument, at time: Double? = nil) {
        guard playbackAllowed else { return }
        if playback.assetID == nil || !document.audioFiles.contains(where: { $0.id == playbackAssetID }) {
            guard let asset = document.audioFiles.first(where: { $0.source == .mixed }) ?? document.audioFiles.first else { return }
            selectAudio(asset, document: document)
        }
        playback.toggle(at: time)
    }

    func seek(_ time: Double) {
        guard playbackAllowed else { return }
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
        let language = preferences.interfaceLanguage
        let transcript = document.exportTranscript(language: language)
        let text = "# \(document.title)\n\n\(document.summary)\n\n## \(language.text("전사", "Transcript"))\n\n\(transcript)\n\n## \(language.text("메모", "Notes"))\n\n\(document.notes)\n"
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { errorMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage) }
    }
}

enum SiftUIError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}
