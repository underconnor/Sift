import Foundation
import SiftCore
import SiftTranscription

enum PendingCloudSave {
    case transcript(presetID: String, segments: [TranscriptSegment], contextual: [TranscriptSegment], warnings: [String], partial: Bool)
    case summary(SummaryRevision, replaceTitle: Bool, navigationID: UUID?, warnings: [String])
}

@MainActor
extension WorkspaceModel {
    var pendingCloudPreset: CloudPreset? { CloudCatalog.preset(id: pendingCloudPresetID) }
    var pendingCloudCalls: Int {
        guard let document = pendingCloudDocument, let preset = pendingCloudPreset else { return 0 }
        let duration = document.audioFiles.first(where: { $0.source == .mixed })?.duration
            ?? document.audioFiles.map(\.duration).max() ?? document.duration
        return CloudInferenceService.expectedCalls(preset: preset, seconds: duration)
    }
    var cloudCallLimitReached: Bool {
        guard let limit = preferences.cloud.monthlyCallLimit else { return false }
        return (cloudUsage?.entries.count ?? 0) >= limit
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

    struct SummaryRequest {
        let id: UUID
        let presetID: String
        let automatic: Bool
        let style: SummaryStyle
        let navigationID: UUID?
        let includeReferences: Bool
    }

    /// The labeled summary button or the recording start action with API auto-summary
    /// enabled authorizes transcript text for that recording and provider only.
    func requestConfiguredAPISummary(id: UUID, presetID: String, automatic: Bool,
                                     style: SummaryStyle = .standard, includeReferences: Bool = false) {
        guard let document = documents.first(where: { $0.id == id }), cloudTasks[id] == nil else { return }
        guard !document.displaySegments.isEmpty, pendingCloudSaves[id] == nil else {
            reportSummaryUnavailable()
            return
        }
        if automatic && summaryQueue.contains(where: { $0.id == id }) { return }
        summaryQueue.removeAll { $0.id == id }
        summaryQueue.append(.init(id: id, presetID: presetID, automatic: automatic, style: style,
                                  navigationID: automatic ? nil : documentNavigationID,
                                  includeReferences: !automatic && includeReferences))
        runQueuedSummaries()
    }

    func runQueuedSummaries() {
        guard transcriptEditorID == nil else { return }
        for request in summaryQueue {
            let id = request.id
            guard !busyRecordings.contains(id) else { continue }
            summaryQueue.removeAll { $0.id == id }
            guard let document = documents.first(where: { $0.id == id }) else { continue }
            guard !document.displaySegments.isEmpty, canStartCloudJob(for: document) else {
                reportSummaryUnavailable()
                continue
            }
            guard verifyCloudSettings() else { continue }
            guard preferences.summaryExecution == .api, !request.automatic || preferences.shouldSummarizeAfterStop else {
                reportChangedSettings()
                continue
            }
            guard preferences.cloud.summaryPresetID == request.presetID,
                  let preset = CloudCatalog.preset(id: request.presetID), preset.kind == .summary else {
                errorMessage = preferences.interfaceLanguage.text("요약 모델이 변경되었습니다. 문서에서 다시 요약해 주세요.",
                                                                  "The summary model changed. Run the summary again from the document.")
                continue
            }
            let job = ApprovedCloudRequest(document: document, action: .summarize, preset: preset,
                context: request.includeReferences && preset.supportsReferences ? referenceContext(document) : "",
                speakerLanguage: preferences.interfaceLanguage, preferences: preferences.cloud,
                autoTitle: preferences.autoTitle, navigationID: request.navigationID, style: request.style)
            summarizing[id] = request.style
            startCloudJob(job)
        }
    }

    private func reportSummaryUnavailable() {
        errorMessage = preferences.interfaceLanguage.text("저장된 전사가 준비되면 요약을 다시 실행해 주세요.",
                                                          "Run the summary again when the transcript is saved and ready.")
    }

    private func reportChangedSettings() {
        errorMessage = preferences.interfaceLanguage.text("설정이 바뀌어 전송을 중단했습니다. 설정을 확인한 후 다시 실행해 주세요.",
                                                          "Settings changed. Nothing was sent. Review your settings and try again.")
    }

    private func canStartCloudJob(for document: RecordingDocument) -> Bool {
        document.id != recordingID && !busyRecordings.contains(document.id) && cloudTasks[document.id] == nil
            && pendingCloudSaves[document.id] == nil && document.status != .recording && document.status != .processing
    }

    func requestCloudTranscription() {
        guard let document = selectedDocument, transcriptEditorID == nil, !showCloudConsent,
              canStartCloudJob(for: document), verifyCloudSettings() else { return }
        pendingCloudID = document.id
        pendingCloudPresetID = effectiveModel(for: document)
        useReferenceContext = false
        refreshCloudUsage()
        showCloudConsent = true
    }

    struct ApprovedCloudRequest {
        let document: RecordingDocument
        let action: CloudAction
        let preset: CloudPreset
        let context: String
        let speakerLanguage: InterfaceLanguage
        let preferences: CloudPreferences
        let autoTitle: Bool
        let navigationID: UUID?
        let style: SummaryStyle
    }

    private func performCloudAction(_ approved: ApprovedCloudRequest) async {
        let document = approved.document
        let id = document.id
        guard id != recordingID, !busyRecordings.contains(id), documents.contains(where: { $0.id == id }), let store else { return }
        let key: String
        do {
            try Task.checkCancellation()
            if let limit = approved.preferences.monthlyCallLimit {
                let ledger = CloudUsageLedger(rootURL: store.rootURL)
                let used = try await Task.detached(priority: .utility) { try ledger.snapshot().entries.count }.value
                guard used < limit else { throw CloudUsageError.callLimitReached }
            }
            try Task.checkCancellation()
            guard verifyCloudSettings() else { return }
            guard preferences.cloud == approved.preferences else { reportChangedSettings(); return }
            if approved.action == .summarize {
                guard preferences.summaryExecution == .api,
                      approved.navigationID != nil || preferences.shouldSummarizeAfterStop else { reportChangedSettings(); return }
                guard let latest = documents.first(where: { $0.id == id }), !busyRecordings.contains(id),
                      latest.displaySegments == document.displaySegments else { reportSummaryUnavailable(); return }
            }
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
        // Summary progress lives in summarizing. Only audio work owns capture/transcript status.
        if approved.action == .transcribe {
            guard patch(id: id, { $0.status = .processing; $0.lastError = nil }) else { return }
        }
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
                let result = try await runAPISummary(service, approved, key)
                let revision = SummaryRevision(modelID: "\(approved.preset.provider.rawValue):\(approved.preset.id)",
                    transcriptFingerprint: Self.transcriptFingerprint(document), content: result.summary,
                    generatedTitle: result.generatedTitle, includedReferences: !approved.context.isEmpty, style: approved.style)
                pendingCloudSaves[id] = .summary(revision, replaceTitle: approved.autoTitle, navigationID: approved.navigationID, warnings: result.warnings)
            }
            pendingCloudTitles[id] = document.title
            retryCloudSave(id: id)
        } catch {
            let message = Task.isCancelled
                ? preferences.interfaceLanguage.text("작업을 취소했습니다. 기존 녹음과 전사는 보관됩니다. 전송된 요청에는 비용이 발생할 수 있습니다.", "Cancelled. Existing recordings and text are preserved. Requests already sent may incur charges.")
                : error.localizedDescription
            if approved.action == .transcribe {
                patch(id: id) { $0.status = document.status == .ready ? .ready : .failed; $0.lastError = message }
            }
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
                && (warnings.isEmpty || patch(id: id) { doc in
                    for warning in warnings { doc.addTranscriptionWarning(warning) }
                })
        }
        if saved {
            pendingCloudSaves[id] = nil
            pendingCloudTitles[id] = nil
            activityMessage = preferences.interfaceLanguage.text("결과를 저장했습니다.", "Results saved.")
            Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
            runQueuedSummaries()
        } else {
            errorMessage = preferences.interfaceLanguage.text("응답은 받았지만 결과를 저장하지 못했습니다. 문서에서 ‘결과 저장 다시 시도’를 눌러 주세요. 다시 전송하지 않습니다.", "The response arrived but could not be saved. Use Retry saving results in the document; no new upload is needed.")
        }
    }

    func discardCloudResult(id: UUID) {
        guard let discarded = pendingCloudSaves.removeValue(forKey: id) else { return }
        pendingCloudTitles[id] = nil
        if case .transcript = discarded, documents.contains(where: { $0.id == id }) {
            patch(id: id) {
                $0.status = .failed
                $0.lastError = preferences.interfaceLanguage.text("저장하지 못한 API 응답을 버렸습니다. 기존 원본과 저장된 전사는 보관됩니다.", "The unsaved API response was discarded. Existing audio and saved text are kept.")
            }
        }
        Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
        runQueuedSummaries()
    }

    @discardableResult
    func launchCloudAction() -> Task<Void, Never>? {
        guard verifyCloudSettings() else { dismissCloudConsent(); return nil }
        guard let document = pendingCloudDocument, let preset = pendingCloudPreset,
              !cloudUsageRefreshing, cloudUsageError == nil, cloudUsage != nil, !cloudCallLimitReached,
              preset.kind == .transcription,
              cloudTasks[document.id] == nil, !busyRecordings.contains(document.id), pendingCloudSaves[document.id] == nil else { return nil }
        let approved = ApprovedCloudRequest(document: document, action: .transcribe, preset: preset,
            context: useReferenceContext && preset.supportsReferences ? referenceContext(document) : "",
            speakerLanguage: preferences.interfaceLanguage,
            preferences: preferences.cloud, autoTitle: preferences.autoTitle, navigationID: documentNavigationID, style: .standard)
        dismissCloudConsent()
        return startCloudJob(approved)
    }

    @discardableResult
    private func startCloudJob(_ approved: ApprovedCloudRequest) -> Task<Void, Never> {
        let document = approved.document
        let task = Task {
            defer {
                self.summarizing[document.id] = nil
                self.cloudTasks[document.id] = nil
                self.runQueuedSummaries()
            }
            await self.performCloudAction(approved)
        }
        cloudTasks[document.id] = task
        return task
    }

    private func referenceContext(_ document: RecordingDocument) -> String {
        String(document.attachments.map(\.extractedText).joined(separator: "\n\n").prefix(12000))
    }
    func dismissCloudConsent() {
        showCloudConsent = false
        pendingCloudID = nil
        useReferenceContext = false
    }
    func cancelCloudAction(id: UUID) { cloudTasks[id]?.cancel() }
}
