import Foundation
import SiftCore
import SiftTranscription

enum PendingCloudSave {
    case transcript(presetID: String, segments: [TranscriptSegment], contextual: [TranscriptSegment], warnings: [String], partial: Bool)
    case summary(SummaryRevision, replaceTitle: Bool, navigationID: UUID?, warnings: [String])
}

@MainActor
final class SummaryConsentQueue {
    struct Request {
        let id: UUID
        let presetID: String
        let automatic: Bool
    }
    var waiting: [Request] = []
    var presentedAutomatically = false
    var dismissing = false
}

@MainActor
extension WorkspaceModel {
    var pendingCloudPreset: CloudPreset? { CloudCatalog.preset(id: pendingCloudPresetID) }
    var pendingCloudEstimate: Double {
        guard let document = pendingCloudDocument, let preset = pendingCloudPreset else { return 0 }
        let duration = document.audioFiles.first(where: { $0.source == .mixed })?.duration ?? document.audioFiles.map(\.duration).max() ?? document.duration
        let context = useReferenceContext && preset.supportsReferences ? referenceContext(document) : ""
        if preset.kind == .summary {
            return (try? CloudInferenceService.estimatedSummaryUSD(presetID: preset.id, segments: document.displaySegments,
                                                                  context: context, speakerLanguage: preferences.interfaceLanguage)) ?? 0
        }
        return preset.estimatedUSD(audioSeconds: duration,
                                   inputBytes: document.exportTranscript(language: preferences.interfaceLanguage).utf8.count + context.utf8.count)
    }
    var pendingCloudExceedsBudget: Bool {
        guard let budget = preferences.cloud.monthlyBudgetUSD else { return false }
        return (cloudUsage?.estimatedUSD ?? 0) + pendingCloudEstimate > budget
    }
    func refreshCloudUsage() {
        guard let store else { return }
        let ledger = CloudUsageLedger(rootURL: store.rootURL)
        let token = UUID()
        cloudUsageRefreshID = token
        cloudUsageRefreshing = true
        cloudUsageRefreshTask = Task {
            defer { if token == cloudUsageRefreshID { cloudUsageRefreshing = false } }
            do {
                let snapshot = try await Task.detached(priority: .utility) { try ledger.snapshot() }.value
                guard token == cloudUsageRefreshID else { return }
                cloudUsage = snapshot
                cloudUsageError = nil
            } catch { if token == cloudUsageRefreshID { cloudUsageError = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage) } }
        }
    }

    func requestCloud(_ action: CloudAction) {
        guard let document = selectedDocument else { return }
        showConsent(for: document, action: action, presetID: action == .transcribe ? effectiveModel(for: document) : preferences.cloud.summaryPresetID, automatic: false)
    }

    func requestConfiguredAPISummary(id: UUID, presetID: String, automatic: Bool) {
        guard let document = documents.first(where: { $0.id == id }), !document.displaySegments.isEmpty,
              !(showCloudConsent && pendingCloudAction == .summarize && pendingCloudID == id) else { return }
        if automatic && summaryConsentQueue.waiting.contains(where: { $0.id == id }) { return }
        summaryConsentQueue.waiting.removeAll { $0.id == id }
        summaryConsentQueue.waiting.append(.init(id: id, presetID: presetID, automatic: automatic))
        offerQueuedSummaryConsent()
    }

    /// Called after the previous sheet has actually left the window.
    func presentNextSummaryConsent() {
        summaryConsentQueue.dismissing = false
        offerQueuedSummaryConsent()
    }

    func offerQueuedSummaryConsent() {
        guard transcriptEditorID == nil, !showCloudConsent, !summaryConsentQueue.dismissing else { return }
        summaryConsentQueue.waiting.removeAll { request in
            !documents.contains { $0.id == request.id } ||
                (request.automatic && (!preferences.shouldSummarizeAfterStop || preferences.summaryExecution != .api))
        }
        for request in summaryConsentQueue.waiting {
            guard let document = documents.first(where: { $0.id == request.id }), !document.displaySegments.isEmpty,
                  canPresentConsent(for: document) else { continue }
            // An eligible request is consumed even if integrity verification rejects it.
            // A later explicit retry uses the current settings instead of a stale queued model.
            summaryConsentQueue.waiting.removeAll { $0.id == request.id }
            showConsent(for: document, action: .summarize,
                        presetID: request.automatic ? request.presetID : preferences.cloud.summaryPresetID,
                        automatic: request.automatic)
            return
        }
    }

    private func canPresentConsent(for document: RecordingDocument) -> Bool {
        document.id != recordingID && !busyRecordings.contains(document.id) && cloudTasks[document.id] == nil
            && pendingCloudSaves[document.id] == nil && document.status != .recording && document.status != .processing
    }

    private func showConsent(for document: RecordingDocument, action: CloudAction, presetID: String, automatic: Bool) {
        guard transcriptEditorID == nil, !showCloudConsent, canPresentConsent(for: document), verifyCloudSettings() else { return }
        pendingCloudID = document.id
        pendingCloudAction = action
        pendingCloudPresetID = presetID
        summaryConsentQueue.presentedAutomatically = automatic
        useReferenceContext = false
        refreshCloudUsage()
        showCloudConsent = true
    }

    private struct ApprovedCloudRequest {
        let document: RecordingDocument
        let action: CloudAction
        let preset: CloudPreset
        let context: String
        let speakerLanguage: InterfaceLanguage
        let preferences: CloudPreferences
        let autoTitle: Bool
        let navigationID: UUID?
    }

    private func performCloudAction(_ approved: ApprovedCloudRequest) async {
        let document = approved.document
        let id = document.id
        guard id != recordingID, !busyRecordings.contains(id), documents.contains(where: { $0.id == id }), let store else { return }
        let key: String
        do {
            guard let saved = try providerKeyLoader(approved.preset.provider), !saved.isEmpty else {
                errorMessage = preferences.interfaceLanguage.text("설정에서 \(approved.preset.provider.displayName) API 키를 먼저 저장해 주세요.", "Save your \(approved.preset.provider.displayName) API key in Settings first.")
                return
            }
            key = saved
        } catch { errorMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage); return }
        busyRecordings.insert(id)
        Self.hasActiveWork = true
        defer {
            busyRecordings.remove(id)
            cloudTasks[id] = nil
            Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
            refreshCloudUsage()
        }
        guard patch(id: id, { $0.status = .processing; $0.lastError = nil }) else { return }
        do {
            let service = CloudInferenceService(ledger: CloudUsageLedger(rootURL: store.rootURL), preferences: approved.preferences)
            switch approved.action {
            case .transcribe:
                guard await prepareLocalMix(id: id), let prepared = documents.first(where: { $0.id == id }) else {
                    throw SiftUIError.message(preferences.interfaceLanguage.text("원본 트랙을 혼합하지 못했습니다. 원본은 보관되어 있으며 다시 시도할 수 있습니다.", "The original tracks could not be mixed. They are preserved and you can retry."))
                }
                try Task.checkCancellation()
                guard let audio = prepared.audioFiles.first(where: { $0.source == .mixed }) ?? (prepared.audioFiles.count == 1 ? prepared.audioFiles.first : nil) else {
                    throw SiftUIError.message(preferences.interfaceLanguage.text("전사할 오디오가 없습니다.", "No audio is available to transcribe."))
                }
                let result = try await service.transcribe(audioURL: store.audioURL(recordingID: id, asset: audio), recordingID: id,
                    presetID: approved.preset.id, language: document.language, context: approved.context, apiKey: key)
                guard !result.segments.isEmpty || !result.contextualSegments.isEmpty else { throw SiftUIError.message(preferences.interfaceLanguage.text("음성을 찾지 못했습니다. 원본은 보관되어 있습니다.", "No speech was found. The original audio is preserved.")) }
                let referenceOnly = !approved.context.isEmpty && approved.preset.id != "sift-dual-pass"
                pendingCloudSaves[id] = .transcript(presetID: approved.preset.id, segments: referenceOnly ? [] : result.segments,
                    contextual: referenceOnly ? result.segments : result.contextualSegments, warnings: result.warnings, partial: result.isPartial)
            case .summarize:
                let result = try await service.summarize(recordingID: id, presetID: approved.preset.id,
                    segments: document.displaySegments, context: approved.context, speakerLanguage: approved.speakerLanguage, apiKey: key)
                let revision = SummaryRevision(modelID: "\(approved.preset.provider.rawValue):\(approved.preset.id)",
                    transcriptFingerprint: Self.transcriptFingerprint(document), content: result.summary,
                    generatedTitle: result.generatedTitle, includedReferences: !approved.context.isEmpty)
                pendingCloudSaves[id] = .summary(revision, replaceTitle: approved.autoTitle, navigationID: approved.navigationID, warnings: result.warnings)
            }
            pendingCloudTitles[id] = document.title
            retryCloudSave(id: id)
        } catch {
            let message = Task.isCancelled
                ? preferences.interfaceLanguage.text("작업을 취소했습니다. 기존 녹음과 전사는 보관됩니다. 전송된 요청에는 비용이 발생할 수 있습니다.", "Cancelled. Existing recordings and text are preserved. Requests already sent may incur charges.")
                : error.localizedDescription
            patch(id: id) { $0.status = document.status == .ready ? .ready : .failed; $0.lastError = message }
            errorMessage = LocalWorkspaceController.displayMessage(message, language: preferences.interfaceLanguage)
        }
    }

    func retryCloudSave(id: UUID) {
        guard let result = pendingCloudSaves[id], restoreDocumentForRetry(id: id) else { return }
        let saved: Bool
        switch result {
        case let .transcript(preset, segments, contextual, warnings, partial):
            saved = patch(id: id) {
                let preserveCurrent = partial && !$0.displaySegments.isEmpty
                $0.applyFinalTranscript(segments, activate: !preserveCurrent)
                if !segments.isEmpty && !partial { $0.pendingLocalFinalizationFrom = nil; $0.modelID = preset }
                $0.applyContextualTranscript(contextual, partial: partial)
                for warning in warnings { $0.addTranscriptionWarning(warning) }
                $0.status = partial ? .failed : .ready
                $0.lastError = partial ? preferences.interfaceLanguage.text("일부 구간만 처리되었습니다. 이전 전사가 있으면 유지하며 새 결과는 전사 이력에서 확인할 수 있습니다.", "Only part of the audio was processed. Any previous transcript is kept; the new result is available in Transcript history.") : nil
            }
        case let .summary(revision, replaceTitle, navigationID, warnings):
            saved = saveGeneratedSummary(revision, id: id, replaceTitle: replaceTitle, navigationID: navigationID)
                && patch(id: id) { doc in
                    doc.status = .ready; doc.lastError = nil
                    for warning in warnings { doc.addTranscriptionWarning(warning) }
                }
        }
        if saved {
            pendingCloudSaves[id] = nil
            pendingCloudTitles[id] = nil
            activityMessage = preferences.interfaceLanguage.text("결과를 저장했습니다.", "Results saved.")
            Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
            offerQueuedSummaryConsent()
        } else {
            errorMessage = preferences.interfaceLanguage.text("응답은 받았지만 결과를 저장하지 못했습니다. 문서에서 ‘결과 저장 다시 시도’를 눌러 주세요. 다시 전송하지 않습니다.", "The response arrived but could not be saved. Use Retry saving results in the document; no new upload is needed.")
        }
    }

    func discardCloudResult(id: UUID) {
        guard pendingCloudSaves.removeValue(forKey: id) != nil else { return }
        pendingCloudTitles[id] = nil
        if documents.contains(where: { $0.id == id }) {
            patch(id: id) {
                $0.status = .failed
                $0.lastError = preferences.interfaceLanguage.text("저장하지 못한 API 응답을 버렸습니다. 기존 원본과 저장된 전사는 보관됩니다.", "The unsaved API response was discarded. Existing audio and saved text are kept.")
            }
        }
        Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
        offerQueuedSummaryConsent()
    }

    @discardableResult
    func launchCloudAction() -> Task<Void, Never>? {
        guard verifyCloudSettings() else { dismissCloudConsent(); return nil }
        guard let document = pendingCloudDocument, let preset = pendingCloudPreset,
              !cloudUsageRefreshing, cloudUsageError == nil, cloudUsage != nil,
              preset.kind == (pendingCloudAction == .transcribe ? .transcription : .summary),
              cloudTasks[document.id] == nil, !busyRecordings.contains(document.id), pendingCloudSaves[document.id] == nil else { return nil }
        let approved = ApprovedCloudRequest(document: document, action: pendingCloudAction, preset: preset,
            context: useReferenceContext && preset.supportsReferences ? referenceContext(document) : "",
            speakerLanguage: preferences.interfaceLanguage,
            preferences: preferences.cloud, autoTitle: preferences.autoTitle, navigationID: summaryConsentQueue.presentedAutomatically ? nil : documentNavigationID)
        dismissCloudConsent()
        let task = Task {
            defer { self.cloudTasks[document.id] = nil; self.offerQueuedSummaryConsent() }
            await self.performCloudAction(approved)
        }
        cloudTasks[document.id] = task
        return task
    }

    private func referenceContext(_ document: RecordingDocument) -> String {
        String(document.attachments.map(\.extractedText).joined(separator: "\n\n").prefix(12000))
    }
    func dismissCloudConsent() {
        if showCloudConsent { summaryConsentQueue.dismissing = true }
        showCloudConsent = false
        pendingCloudID = nil
        useReferenceContext = false
        summaryConsentQueue.presentedAutomatically = false
    }
    func cancelCloudAction(id: UUID) { cloudTasks[id]?.cancel() }
}
