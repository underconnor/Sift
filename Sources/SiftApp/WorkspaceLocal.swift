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
    var localModelStatus: String { localAI.status }
    var localCaptionStatus: String {
        if startingRecording && !capture.isRecording { return "오디오 입력을 준비하고 있습니다." }
        if let captureInterruption { return captureInterruption }
        if recordingID != nil {
            if let failure = capture.pcmStreamError { return failure }
            if !localAI.ready { return localAI.captionStatus }
            return capture.pcmStreamLagging ? "전사가 녹음을 따라잡는 중…" : localAI.captionStatus
        }
        if let document = documents.first(where: { $0.id == lastRecordedID }),
           document.pendingLocalFinalizationFrom != nil {
            if let issue = document.localFinalizationIssue { return issue.message }
            if !isLocalProcessing(document.id) { return "전사 마무리 대기 · 녹음 문서에서 계속할 수 있습니다." }
        }
        return localAI.captionStatus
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
    }
    func preferencesDidChange() {
        guard settingsActivated else { return }
        do { try preferencesRepository?.save(preferences) }
        catch { errorMessage = "설정을 저장하지 못했습니다: \(error.localizedDescription)" }
        refreshLocalModels(prewarm: recordingID == nil && busyRecordings.isEmpty)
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
        guard let id = selectedLocalModel?.id else { errorMessage = "사용할 전사 모델을 선택해 주세요."; return }
        localAI.download(modelID: id) { [weak self] error in self?.errorMessage = error }
    }
    func cancelLocalDownload() { localAI.cancelDownload() }
    func downloadSummaryModel() { localAI.downloadSummary(summaryModel) { [weak self] error in self?.errorMessage = error } }
    func cancelSummaryDownload() { localAI.cancelSummaryDownload() }
    func cancelSpeakerDownload() { localAI.cancelSpeakerDownload() }
    func downloadSpeakerModel() { localAI.downloadSpeakers { [weak self] error in self?.errorMessage = error } }
    func releaseRecordingActivity() {
        if let idleSleepActivity { ProcessInfo.processInfo.endActivity(idleSleepActivity) }
        idleSleepActivity = nil
    }

    static func transcriptFingerprint(_ document: RecordingDocument) -> String {
        SHA256.hash(data: Data(document.exportTranscript().utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func summaryIsOutdated(_ document: RecordingDocument) -> Bool {
        guard let latest = document.summaryRevisions.last else { return false }
        return latest.transcriptFingerprint != Self.transcriptFingerprint(document)
    }
    func summarizeLocally() {
        guard recordingID == nil, let id = selection, !busyRecordings.contains(id) else { return }
        let frozen = preferences
        let navigationID = documentNavigationID
        launchLocal(id: id) { await self.generateSummary(id: id, preferences: frozen, navigationID: navigationID) }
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
                        $0.contextualSegments = rows
                        $0.addTranscriptionWarning("자료 용어를 참고한 결과를 용어 검토에 저장했습니다. 원문과 대조해 주세요.")
                    } else { $0.applyFinalTranscript(rows); $0.pendingLocalFinalizationFrom = nil }
                    if includeQuietSpeech { $0.addTranscriptionWarning("작은 목소리를 확인하기 위해 말소리 검출 없이 다시 전사했습니다. 잡음이 글자로 나타날 수 있으니 원음과 대조해 주세요.") }
                    $0.modelID = model.id; $0.status = .ready; $0.lastError = nil
                }) else { return }
                if !useReferences { await self.assignSpeakers(id: id, enabled: frozen.diarizationEnabled) }
                else if self.selection == id { self.tab = .context }
                self.activityMessage = "로컬 전사를 저장했습니다."
            } catch { self.errorMessage = error.localizedDescription }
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
            if frozen.shouldSummarizeAfterStop { await self.generateSummary(id: id, preferences: frozen) }
        }
    }
    /// Mix only after originals are committed. Cancelling keeps both original tracks.
    private func prepareLocalMix(id: UUID, finalizeFrom: Double? = nil) async -> Bool {
        guard let document = documents.first(where: { $0.id == id }), let store else { return false }
        if document.audioFiles.contains(where: { $0.source == .mixed }) || document.audioFiles.count <= 1 { return true }
        let originals = document.audioFiles.filter { $0.source == .microphone || $0.source == .system }
        guard originals.count == 2 else { return false }
        var output: URL?
        do {
            try Task.checkCancellation()
            let urls = try originals.map { try store.audioURL(recordingID: id, asset: $0) }
            let file = try store.directory(for: id).appendingPathComponent("mixed-\(UUID().uuidString).m4a")
            output = file
            try await CaptureAudioExporter.export(tracks: urls, to: file)
            try Task.checkCancellation()
            let asset = AudioAsset(relativePath: file.lastPathComponent, source: .mixed, duration: originals.map(\.duration).max() ?? 0)
            guard patch(id: id, { $0.audioFiles.insert(asset, at: 0) }) else {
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
        let finals = document.segments.filter { $0.origin == .final && $0.revisionID == document.activeFinalRevisionID }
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
                Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty
                if settingsActivated, recordingID == nil, busyRecordings.isEmpty { refreshLocalModels(prewarm: true) }
            }
            await operation()
        }
    }
    func isLocalProcessing(_ id: UUID) -> Bool { localTasks[id] != nil }
    func cancelLocalWork(_ id: UUID) { localTasks[id]?.cancel() }
    private func generateSummary(id: UUID, preferences frozen: SiftPreferences, navigationID: UUID? = nil) async {
        guard let document = documents.first(where: { $0.id == id }), !document.displaySegments.isEmpty else { return }
        let model = LocalSummaryModel(rawValue: frozen.summaryModelID) ?? .recommended
        do {
            let fingerprint = Self.transcriptFingerprint(document)
            let result = try await localAI.summary.generate(transcript: document.exportTranscript(), language: frozen.language.inferenceCode, model: model)
            try Task.checkCancellation()
            let revision = SummaryRevision(modelID: model.provenanceID, transcriptFingerprint: fingerprint, content: result.summary, generatedTitle: result.title, condensedFromSections: result.condensedFromSections)
            guard saveGeneratedSummary(revision, id: id, replaceTitle: frozen.autoTitle, navigationID: navigationID) else { return }
            activityMessage = "요약과 제목을 Mac에서 만들었습니다."
        } catch { errorMessage = Task.isCancelled ? "요약을 취소했습니다. 기존 내용은 보관됩니다." : error.localizedDescription }
    }

    func saveGeneratedSummary(_ revision: SummaryRevision, id: UUID, replaceTitle: Bool, navigationID: UUID?) -> Bool {
        // Flush an in-flight title edit before applying the generated title.
        DocumentTextWriter.shared.flush(id, model: self)
        guard DocumentTextWriter.shared.pending[id] == nil,
              patch(id: id, { $0.applySummary(revision, replaceTitle: replaceTitle) }) else { return false }
        if selection == id, navigationID == documentNavigationID { tab = .summary }
        return true
    }
    private func assignSpeakers(id: UUID, enabled: Bool) async {
        guard enabled, LocalSpeakerService.isSupported, localAI.speakers.isInstalled,
              let document = documents.first(where: { $0.id == id }), !document.displaySegments.isEmpty, let store else { return }
        do {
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
