import Foundation
import CryptoKit
import SiftCore
import SiftCapture
import SiftSummary
import SiftSpeakers

@MainActor
extension WorkspaceModel {
    var selectedLocalModel: LocalModelDescriptor? { preferences.selectedModel(hardware: hardwareProfile) }
    var recommendedLocalModel: LocalModelDescriptor? { preferences.recommendedModel(hardware: hardwareProfile) }
    var localModelStatus: String { localMessage(localAI.status) }
    private func localMessage(_ message: String) -> String {
        LocalWorkspaceController.displayMessage(message, language: preferences.interfaceLanguage)
    }
    var localCaptionStatus: String {
        if startingRecording && !capture.isRecording { return preferences.interfaceLanguage.text("오디오 입력을 준비하고 있습니다.", "Preparing audio input.") }
        if let captureInterruption { return localMessage(captureInterruption) }
        if recordingID != nil {
            if capture.isPaused { return preferences.interfaceLanguage.text("일시정지한 동안의 소리는 저장되지 않습니다.", "Audio is not saved while paused.") }
            if let failure = capture.pcmStreamError { return localMessage(failure) }
            if !localAI.ready { return localMessage(localAI.captionStatus) }
            return capture.pcmStreamLagging ? preferences.interfaceLanguage.text("전사가 녹음을 따라잡는 중…", "Transcription is catching up…") : localMessage(localAI.captionStatus)
        }
        if let document = documents.first(where: { $0.id == lastRecordedID }),
           document.pendingLocalFinalizationFrom != nil {
            if let issue = document.localFinalizationIssue { return localMessage(issue.message) }
            if !isLocalProcessing(document.id) { return preferences.interfaceLanguage.text("전사 마무리 대기 · 녹음 문서에서 계속할 수 있습니다.", "Transcription pending. Continue from the recording document.") }
        }
        return localMessage(localAI.captionStatus)
    }
    var localDownloadProgress: Double? { localAI.downloadProgress }
    var localModelReady: Bool { localAI.isReady(modelID: selectedLocalModel?.id) }
    var localModelInstalled: Bool { localAI.installed }
    var summaryModelInstalled: Bool { localAI.summaryInstalled }
    var summaryDownloadProgress: Double? { localAI.summaryProgress }
    var speakerModelInstalled: Bool { localAI.speakerInstalled }
    var speakerDownloadProgress: Double? { localAI.speakerProgress }
    var localBusy: Bool { localAI.busy }
    var liveSegments: [TranscriptSegment] { documents.first { $0.id == (recordingID ?? lastRecordedID) }?.displaySegments ?? [] }
    var summaryModel: LocalSummaryModel { LocalSummaryModel(rawValue: preferences.summaryModelID) ?? .recommended }

    func activateLocalModels() {
        guard !settingsActivated else { return }
        settingsActivated = true
        refreshLocalModels(prewarm: true)
        refreshSearchIndexOnLaunch()
        refreshCloudUsage()
    }
    func preferencesDidChange(previous: SiftPreferences) {
        // Loading saved preferences runs before the local controller is initialized.
        guard localAI != nil else { return }
        guard preferenceLoadStatus.isUsable else {
            restorePreferences(previous)
            errorMessage = settingsIntegrityMessage
            return
        }
        do {
            guard let preferencesRepository else {
                throw SiftUIError.message(previous.interfaceLanguage.text("설정 저장 위치를 열 수 없습니다.", "The settings folder is unavailable."))
            }
            try preferencesRepository.save(preferences)
            preferenceLoadStatus = .saved
        } catch {
            restorePreferences(previous)
            if let storageError = error as? PreferenceStorageError {
                switch storageError {
                case .malformed: restrictSettings(.malformed)
                case .newerVersion: restrictSettings(.newerVersion)
                default: break
                }
            }
            if let settingsIntegrityMessage {
                errorMessage = settingsIntegrityMessage
                return
            }
            errorMessage = previous.interfaceLanguage.text("변경 사항을 저장하지 못해 이전 설정으로 되돌렸습니다.", "Could not save your changes. Your previous settings were restored.") + " " + error.localizedDescription
            return
        }
        guard settingsActivated, previous.selectedModel(hardware: hardwareProfile)?.id != selectedLocalModel?.id ||
                previous.summaryModelID != preferences.summaryModelID else { return }
        refreshLocalModels(prewarm: recordingID == nil && busyRecordings.isEmpty)
    }

    private func restorePreferences(_ saved: SiftPreferences) {
        restoringPreferences = true
        preferences = saved
        restoringPreferences = false
    }

    private func restrictSettings(_ status: PreferenceLoadStatus) {
        preferenceLoadStatus = status
        var safe = SiftPreferences.recoveryDefaults
        safe.interfaceLanguage = preferences.interfaceLanguage
        restorePreferences(safe)
    }

    var settingsIntegrityMessage: String? {
        let language = preferences.interfaceLanguage
        switch preferenceLoadStatus {
        case .missing, .saved: return nil
        case .malformed: return language.text("설정 파일을 읽을 수 없어 유료 클라우드 작업과 MCP 접근을 차단했습니다. 설정에서 파일을 백업하고 복구할 수 있습니다.", "Paid cloud work and MCP access are blocked because the settings file is damaged. Back up and reset the file in Settings.")
        case .newerVersion: return language.text("더 최신 버전의 Sift에서 저장한 설정입니다. 클라우드 작업과 MCP 접근을 다시 사용하려면 Sift를 업데이트해 주세요.", "A newer version of Sift saved these settings. Update Sift to resume cloud work and MCP access.")
        case .unavailable: return language.text("설정 파일에 접근할 수 없어 클라우드 작업과 MCP 접근을 차단했습니다. 저장 위치와 권한을 확인해 주세요.", "Cloud work and MCP access are blocked because Sift cannot access the settings file. Check its location and permissions.")
        }
    }

    /// Re-read on both sides of the consent sheet, before accessing credentials.
    func verifyCloudSettings() -> Bool {
        guard preferenceLoadStatus.isUsable else { errorMessage = settingsIntegrityMessage; return false }
        do {
            guard let repository = preferencesRepository else { throw CocoaError(.fileReadUnknown) }
            let loaded = try repository.loadWithStatus(defaults: preferences)
            guard loaded.status.isUsable else {
                restrictSettings(loaded.status)
                errorMessage = settingsIntegrityMessage
                return false
            }
            if loaded.status == .saved, (loaded.preferences.cloud != preferences.cloud || loaded.preferences.summaryExecution != preferences.summaryExecution || loaded.preferences.shouldSummarizeAfterStop != preferences.shouldSummarizeAfterStop) {
                restorePreferences(loaded.preferences)
                preferenceLoadStatus = .saved
                errorMessage = preferences.interfaceLanguage.text("클라우드 설정이 변경되었습니다. 현재 설정을 확인하고 다시 요청해 주세요.", "Cloud settings changed. Review them and request the action again.")
                return false
            }
            return true
        } catch {
            restrictSettings(.unavailable)
            errorMessage = settingsIntegrityMessage
            return false
        }
    }

    func recheckProtectedSettings() {
        guard !preferenceLoadStatus.isUsable, let repository = preferencesRepository else { return }
        do {
            let loaded = try repository.loadWithStatus()
            // A removed file is not evidence that the old budget or access policy was restored.
            guard loaded.status != .missing else { restrictSettings(.unavailable); return }
            if loaded.status.isUsable {
                restorePreferences(loaded.preferences)
                preferenceLoadStatus = loaded.status
                if settingsActivated { refreshLocalModels() }
            } else { restrictSettings(loaded.status) }
        } catch { restrictSettings(.unavailable) }
    }

    func recoverMalformedSettings() {
        guard preferenceLoadStatus == .malformed, let repository = preferencesRepository else { return }
        do {
            let backup = try repository.recoverMalformed()
            recheckProtectedSettings()
            guard preferenceLoadStatus == .saved else { return }
            errorMessage = nil
            activityMessage = preferences.interfaceLanguage.text("복구 전 설정 파일을 백업했습니다.", "Saved a backup of the original settings.") + " " + backup.lastPathComponent
        } catch {
            recheckProtectedSettings()
            errorMessage = preferences.interfaceLanguage.text("설정을 복구하지 못했습니다.", "Could not recover settings.") + " " + error.localizedDescription
        }
    }
    func refreshLocalModels(prewarm: Bool = false) {
        settingsRefresh?.cancel()
        let id = selectedLocalModel?.id, summary = summaryModel
        settingsRefresh = Task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            await localAI.refresh(modelID: id, summaryModel: summary, prewarm: prewarm)
        }
    }
    func downloadLocalModel() {
        guard let id = selectedLocalModel?.id else { errorMessage = preferences.interfaceLanguage.text("사용할 전사 모델을 선택해 주세요.", "Select a transcription model."); return }
        localAI.download(modelID: id) { [weak self] error in self?.reportLocalDownload(error) }
    }
    func cancelLocalDownload() { localAI.cancelDownload() }
    func downloadSummaryModel() { localAI.downloadSummary(summaryModel) { [weak self] error in self?.reportLocalDownload(error) } }
    func cancelSummaryDownload() { localAI.cancelSummaryDownload() }
    func cancelSpeakerDownload() { localAI.cancelSpeakerDownload() }
    func downloadSpeakerModel() { localAI.downloadSpeakers { [weak self] error in self?.reportLocalDownload(error) } }
    private func reportLocalDownload(_ error: Error?) {
        errorMessage = error.map { LocalWorkspaceController.displayError($0, language: preferences.interfaceLanguage) }
    }
    func releaseRecordingActivity() {
        if let idleSleepActivity { ProcessInfo.processInfo.endActivity(idleSleepActivity) }
        idleSleepActivity = nil
    }

    static func transcriptFingerprint(_ document: RecordingDocument) -> String {
        SHA256.hash(data: Data(document.transcriptFingerprintInput.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func summaryIsOutdated(_ document: RecordingDocument) -> Bool {
        guard let latest = document.summaryRevisions.last else { return false }
        return latest.transcriptFingerprint != Self.transcriptFingerprint(document)
    }
    var summaryProviderName: String? {
        guard preferences.summaryExecution == .api else { return nil }
        return CloudCatalog.preset(id: preferences.cloud.summaryPresetID)?.provider.displayName
    }

    var automaticSummaryProvider: String? {
        preferences.shouldSummarizeAfterStop ? summaryProviderName : nil
    }

    var startRecordingLabel: String {
        let language = preferences.interfaceLanguage
        guard let provider = automaticSummaryProvider else { return language.text("새 녹음", "New Recording") }
        return language.text("새 녹음 · \(provider) 자동 요약", "New Recording · \(provider) auto-summary")
    }

    func generateConfiguredSummary(id: UUID? = nil, style: SummaryStyle = .standard, includeReferences: Bool = false) {
        guard let id = id ?? selection, recordingID != id, !busyRecordings.contains(id),
              pendingCloudSaves[id] == nil, cloudTasks[id] == nil,
              let document = documents.first(where: { $0.id == id }), !document.displaySegments.isEmpty,
              document.status != .recording, document.status != .processing else { return }
        if preferences.summaryExecution == .api {
            requestConfiguredAPISummary(id: id, presetID: preferences.cloud.summaryPresetID, automatic: false, style: style, includeReferences: includeReferences)
            return
        }
        guard recordingID == nil else { return }
        let frozen = preferences
        let navigationID = documentNavigationID
        launchLocal(id: id) { await self.generateSummary(id: id, preferences: frozen, navigationID: navigationID, style: style) }
    }
    func transcribeLocally(useReferences: Bool = false, includeQuietSpeech: Bool = false) {
        guard recordingID == nil, let id = selection, !busyRecordings.contains(id),
              let model = selectedLocalModel, let document = selectedDocument, let store else { return }
        let frozen = preferences
        launchLocal(id: id) {
            do {
                guard await self.localAI.engine.isInstalled(modelID: model.id) else { throw SiftUIError.message("설정에서 전사 모델을 먼저 다운로드해 주세요.") }
                guard await self.prepareLocalMix(id: id), let current = self.documents.first(where: { $0.id == id }) else { return }
                let audio = try Self.completeAudio(current)
                let context = useReferences ? String(document.attachments.map(\.extractedText).joined(separator: "\n").prefix(512)) : ""
                self.localAI.invalidateReadiness()
                let rows = try await self.localAI.engine.transcribeFile(audioURL: store.audioURL(recordingID: id, asset: audio), modelID: model.id, language: frozen.language.inferenceCode, context: context, useSpeechDetection: !includeQuietSpeech)
                guard !rows.isEmpty else { throw SiftUIError.message("인식한 음성이 없습니다. 원본과 기존 전사를 보관했습니다.") }
                guard self.patch(id: id, {
                    if useReferences {
                        $0.applyContextualTranscript(rows)
                        $0.addTranscriptionWarning("자료 용어를 참고한 결과를 용어 검토에 저장했습니다. 원문과 대조해 주세요.")
                    } else { $0.applyFinalTranscript(rows); $0.pendingLocalFinalizationFrom = nil }
                    if includeQuietSpeech { $0.addTranscriptionWarning("작은 목소리를 확인하기 위해 말소리 검출 없이 다시 전사했습니다. 잡음이 글자로 나타날 수 있으니 원음과 대조해 주세요.") }
                    $0.modelID = model.id; $0.status = .ready; $0.lastError = nil
                }) else { return }
                if !useReferences { await self.assignSpeakers(id: id, enabled: frozen.diarizationEnabled) }
                else if self.selection == id { self.tab = .context }
                self.activityMessage = self.preferences.interfaceLanguage.text("로컬 전사를 저장했습니다.", "Saved the on-device transcript.")
            } catch { self.errorMessage = self.localMessage(error.localizedDescription) }
        }
    }
    func resumeLocalFinalization(id: UUID) {
        guard recordingID == nil, !busyRecordings.contains(id),
              let document = documents.first(where: { $0.id == id }), let from = document.pendingLocalFinalizationFrom else { return }
        var frozen = preferences
        if !document.modelID.isEmpty { frozen.modelSelection = .manual(id: document.modelID) }
        frozen.language = LocalLanguage(rawValue: document.language) ?? .auto
        // Resuming a transcript does not silently opt into a new automatic summary.
        frozen.autoSummary = false
        finishLocalProcessing(id: id, preferences: frozen, finalizeFrom: from)
    }

    @discardableResult
    func acceptSavedLiveCaptions(id: UUID) -> Bool {
        guard recordingID == nil, !startingRecording, !stoppingRecording, !busyRecordings.contains(id),
              documents.first(where: { $0.id == id })?.canAcceptSavedLiveCaptions == true else { return false }
        var accepted = false
        let saved = patch(id: id) { document in
            guard document.canAcceptSavedLiveCaptions else { return }
            document.pendingLocalFinalizationFrom = nil
            accepted = true
        }
        return saved && accepted
    }

    func finishLocalProcessing(id: UUID, preferences frozen: SiftPreferences, finalizeFrom: Double? = nil) {
        guard !busyRecordings.contains(id) else { return }
        launchLocal(id: id) {
            guard await self.prepareLocalMix(id: id, finalizeFrom: finalizeFrom) else { return }
            if let finalizeFrom, !(await self.finalizeTranscript(id: id, from: finalizeFrom, preferences: frozen)) { return }
            guard !Task.isCancelled else { return }
            await self.assignSpeakers(id: id, enabled: frozen.diarizationEnabled)
            guard !Task.isCancelled else { return }
            if frozen.shouldSummarizeAfterStop {
                if frozen.summaryExecution == .api {
                    self.requestConfiguredAPISummary(id: id, presetID: frozen.cloud.summaryPresetID, automatic: true)
                } else {
                    await self.generateSummary(id: id, preferences: frozen)
                }
            }
        }
    }
    /// Mix only after originals are committed. Cancelling keeps both original tracks.
    func prepareLocalMix(id: UUID, finalizeFrom: Double? = nil) async -> Bool {
        guard let document = documents.first(where: { $0.id == id }), let store else { return false }
        if document.audioFiles.count <= 1 { return true }
        let previousMix = document.audioFiles.first { $0.source == .mixed }
        let originals = document.audioFiles.filter { $0.source == .microphone || $0.source == .system }
        var output: URL?
        do {
            try Task.checkCancellation()
            if let previousMix, FileManager.default.fileExists(atPath: try store.audioURL(recordingID: id, asset: previousMix).path) { return true }
            guard originals.count == 2 else { return false }
            let urls = try originals.map { try store.audioURL(recordingID: id, asset: $0) }
            let file = try store.directory(for: id).appendingPathComponent("mixed-\(UUID().uuidString).m4a")
            output = file
            try await CaptureAudioExporter.export(tracks: urls, to: file)
            try Task.checkCancellation()
            let asset = AudioAsset(relativePath: file.lastPathComponent, source: .mixed, duration: originals.map(\.duration).max() ?? 0)
            guard patch(id: id, {
                if let previousMix { $0.audioFiles.removeAll { $0.id == previousMix.id } }
                $0.audioFiles.insert(asset, at: 0)
            }) else {
                try? FileManager.default.removeItem(at: file)
                return false
            }
            return true
        } catch {
            if let output { try? FileManager.default.removeItem(at: output) }
            if let finalizeFrom {
                saveFinalizationIssue(Task.isCancelled ? .cancelled : .init(kind: .failed, message: error.localizedDescription),
                                      id: id, from: finalizeFrom)
            } else {
                patch(id: id) { $0.addTranscriptionWarning(Task.isCancelled ? "혼합 작업을 취소했습니다. 원본 트랙은 저장되어 있습니다." : error.localizedDescription) }
            }
            return false
        }
    }
    static func finalizationPrefix(of document: RecordingDocument, through time: Double) -> [TranscriptSegment] {
        // Never promote edited copies or older revisions into a new base transcript.
        // Existing edits keep their provenance and match the unchanged prefix by time.
        let finals = document.activeFinalSegments
        let base = finals.isEmpty ? document.segments.filter { $0.origin == .live } : finals
        return base.filter { $0.isFinal && $0.end <= time }
    }
    private func finalizeTranscript(id: UUID, from: Double, preferences frozen: SiftPreferences) async -> Bool {
        guard let document = documents.first(where: { $0.id == id }), let store,
              let model = frozen.selectedModel(hardware: hardwareProfile) else { return false }
        do {
            guard await localAI.engine.isInstalled(modelID: model.id) else {
                throw SiftUIError.message(LocalFinalizationIssue.missingModel.message)
            }
            let audio = try Self.completeAudio(document)
            localAI.invalidateReadiness()
            let tail = try await localAI.engine.transcribeFile(audioURL: store.audioURL(recordingID: id, asset: audio), modelID: model.id, language: frozen.language.inferenceCode, startTime: from)
            try Task.checkCancellation()
            guard commitFinalizationTail(tail, id: id, from: from, baseRevisionID: document.activeFinalRevisionID) else { return false }
            if lastRecordedID == id, recordingID == nil { localAI.captionStatus = "로컬 전사 저장됨" }
            return true
        } catch {
            saveFinalizationIssue(Task.isCancelled ? .cancelled : .init(kind: .failed, message: error.localizedDescription),
                                  id: id, from: from)
            return false
        }
    }

    func commitFinalizationTail(_ tail: [TranscriptSegment], id: UUID, from: Double, baseRevisionID: UUID?) -> Bool {
        var completed = false
        let saved = patch(id: id) { document in
            guard document.pendingLocalFinalizationFrom == from, document.activeFinalRevisionID == baseRevisionID else { return }
            if tail.isEmpty, document.displaySegments.contains(where: { $0.end > from && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                document.recordLocalFinalizationIssue(.emptyTail)
                return
            }
            let prefix = Self.finalizationPrefix(of: document, through: from)
            document.applyFinalTranscript(prefix + tail)
            document.pendingLocalFinalizationFrom = nil
            completed = true
        }
        return saved && completed
    }

    private func saveFinalizationIssue(_ issue: LocalFinalizationIssue, id: UUID, from: Double) {
        patch(id: id) {
            if $0.pendingLocalFinalizationFrom == from { $0.recordLocalFinalizationIssue(issue) }
        }
    }
    private func launchLocal(id: UUID, operation: @escaping @MainActor () async -> Void) {
        busyRecordings.insert(id)
        Self.hasActiveWork = true
        localTasks[id] = Task {
            defer {
                busyRecordings.remove(id); localTasks[id] = nil
                Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
                runQueuedSummaries()
                if settingsActivated, recordingID == nil, busyRecordings.isEmpty { refreshLocalModels(prewarm: true) }
            }
            await operation()
        }
    }
    func isLocalProcessing(_ id: UUID) -> Bool { localTasks[id] != nil }
    func cancelLocalWork(_ id: UUID) { localTasks[id]?.cancel() }
    private func generateSummary(id: UUID, preferences frozen: SiftPreferences, navigationID: UUID? = nil, style: SummaryStyle = .standard) async {
        guard let document = documents.first(where: { $0.id == id }), !document.displaySegments.isEmpty else { return }
        summarizing[id] = style
        defer { summarizing[id] = nil }
        let model = LocalSummaryModel(rawValue: frozen.summaryModelID) ?? .recommended
        do {
            let fingerprint = Self.transcriptFingerprint(document)
            let result = try await localAI.summary.generate(transcript: document.exportTranscript(language: frozen.interfaceLanguage),
                                                            language: frozen.language.inferenceCode, model: model, style: style)
            try Task.checkCancellation()
            let revision = SummaryRevision(modelID: model.provenanceID, transcriptFingerprint: fingerprint, content: result.summary, generatedTitle: result.title, condensedFromSections: result.condensedFromSections, style: style)
            guard saveGeneratedSummary(revision, id: id, replaceTitle: frozen.autoTitle, navigationID: navigationID) else { return }
            activityMessage = preferences.interfaceLanguage.text("요약과 제목을 Mac에서 만들었습니다.", "Created the summary and title on this Mac.")
        } catch {
            errorMessage = Task.isCancelled
                ? preferences.interfaceLanguage.text("요약을 취소했습니다. 기존 내용은 보관됩니다.", "Summary canceled. Your existing content was kept.")
                : LocalWorkspaceController.displayError(error, language: preferences.interfaceLanguage)
        }
    }

    func saveGeneratedSummary(_ revision: SummaryRevision, id: UUID, replaceTitle: Bool, navigationID: UUID?) -> Bool {
        // Flush an in-flight title edit before applying the generated title.
        DocumentTextWriter.shared.flush(id, model: self)
        let canRename = replaceTitle && preferences.autoTitle
        guard DocumentTextWriter.shared.pending[id] == nil,
              patch(id: id, { $0.applySummary(revision, replaceTitle: canRename) }) else { return false }
        if selection == id, navigationID == documentNavigationID { tab = .summary }
        return true
    }
    private func assignSpeakers(id: UUID, enabled: Bool) async {
        guard enabled, let document = documents.first(where: { $0.id == id }),
              !document.displaySegments.isEmpty, let store else { return }
        do {
            guard LocalSpeakerService.isSupported else { throw LocalSpeakerError.unsupported }
            guard localAI.speakers.isInstalled else { throw LocalSpeakerError.modelMissing }
            let audio = try Self.completeAudio(document)
            let intervals = try await localAI.speakers.diarize(audioURL: store.audioURL(recordingID: id, asset: audio))
            try Task.checkCancellation()
            patch(id: id) { $0.segments = SpeakerTimeline.attributing($0.segments, intervals: intervals) }
        } catch {
            let message = Task.isCancelled ? "화자 분석을 취소했습니다." : error.localizedDescription
            patch(id: id) { $0.addTranscriptionWarning(message) }
        }
    }
    private static func completeAudio(_ document: RecordingDocument) throws -> AudioAsset {
        if let mixed = document.audioFiles.first(where: { $0.source == .mixed }) { return mixed }
        guard document.audioFiles.count == 1, let only = document.audioFiles.first else {
            throw SiftUIError.message("전체 녹음을 담은 오디오가 필요합니다. 원본 트랙은 보관되어 있습니다.")
        }
        return only
    }
}
