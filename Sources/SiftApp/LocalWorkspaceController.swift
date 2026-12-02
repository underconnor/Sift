import Foundation
import Combine
import SiftCore
import SiftCapture
import SiftLocal
import SiftSummary
import SiftSpeakers

protocol LocalCaptionStreaming: Sendable {
    func append(samples: [Float], startTime: Double) async throws -> LocalCaptionUpdate?
    func finish() async throws -> LocalCaptionUpdate
}
extension LocalCaptionSession: LocalCaptionStreaming {}

struct LocalSpeechBackend: Sendable {
    let installed: @Sendable (String) async -> Bool
    let prepare: @Sendable (String) async throws -> Void
    let makeSession: @Sendable (String, String) async throws -> any LocalCaptionStreaming
}

/// Owns runtime state independently of the selected document or any SwiftUI view.
@MainActor
final class LocalWorkspaceController: ObservableObject {
    @Published var status = "모델 확인 중"
    @Published var captionStatus = "로컬 전사"
    @Published var installed = false
    @Published var ready = false
    @Published var downloadProgress: Double?
    @Published var summaryInstalled = false
    @Published var summaryProgress: Double?
    @Published var speakerInstalled = false
    @Published var speakerProgress: Double?
    let engine: LocalTranscriptionEngine
    private let speech: LocalSpeechBackend
    let summary: LocalSummaryService
    let speakers: LocalSpeakerService
    private var modelDownload: Task<Void, Never>?
    private var summaryDownload: Task<Void, Never>?
    private var speakerDownload: Task<Void, Never>?
    private var preparation: Task<Void, Error>?
    private var preparedModel: String?
    private var refreshToken = UUID()
    private var recordingToken: UUID?
    private var sessions: [AudioSource: any LocalCaptionStreaming] = [:]
    private var confirmed: [AudioSource: [TranscriptSegment]] = [:]
    private var provisional: [AudioSource: [TranscriptSegment]] = [:]
    private var confirmedThrough: [AudioSource: Double] = [:]
    private var speechFailure: String?
    private var retryAfter: [AudioSource: Double] = [:]
    private var earliestGap: Double?
    private var expectedSources: [AudioSource] = []
    private var inputGate = PCMDeliveryGate()
    private var sessionModel = ""
    private var sessionLanguage = "ko"
    private var publish: (([TranscriptSegment]) -> Void)?

    init(modelsDirectory: URL?, speechBackend: LocalSpeechBackend? = nil) {
        let engine = LocalTranscriptionEngine(modelsDirectory: modelsDirectory)
        self.engine = engine
        speech = speechBackend ?? LocalSpeechBackend(
            installed: { await engine.isInstalled(modelID: $0) },
            prepare: { try await engine.prepare(modelID: $0) },
            makeSession: { try await engine.makeSession(modelID: $0, language: $1) })
        summary = LocalSummaryService(modelsDirectory: modelsDirectory?.appendingPathComponent("Summary"))
        speakers = LocalSpeakerService(modelDirectory: modelsDirectory?.appendingPathComponent("Speakers/\(LocalSpeakerService.modelRevision)"))
    }

    func invalidateReadiness() {
        ready = false; preparedModel = nil; preparation = nil
        if status != "모델 설치됨" { status = "설치됨" }
    }
    func isReady(modelID: String?) -> Bool { ready && preparedModel == modelID }
    var busy: Bool { modelDownload != nil || summaryDownload != nil || speakerDownload != nil }
    var segments: [TranscriptSegment] {
        (confirmed.values.flatMap { $0 } + provisional.values.flatMap { $0 }).sorted {
            $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start
        }
    }

    func refresh(modelID: String?, summaryModel: LocalSummaryModel, prewarm: Bool = false) async {
        let token = UUID()
        refreshToken = token
        let exists = if let modelID { await speech.installed(modelID) } else { false }
        let summary = summary, speakers = speakers
        let available = await Task.detached(priority: .utility) { (summary.isInstalled(summaryModel), speakers.isInstalled) }.value
        guard token == refreshToken, !Task.isCancelled else { return }
        installed = exists
        summaryInstalled = available.0
        speakerInstalled = available.1
        guard recordingToken == nil, modelDownload == nil else { return }
        if !exists { ready = false; status = "모델 다운로드 필요"; return }
        if prewarm, let modelID {
            do { try await prepare(modelID); if token == refreshToken, !Task.isCancelled { status = "실시간 전사 준비됨" } }
            catch {
                guard token == refreshToken, !Task.isCancelled else { return }
                status = error.localizedDescription; ready = false
            }
        } else { status = ready && preparedModel == modelID ? "실시간 전사 준비됨" : "설치됨" }
    }

    private func prepare(_ id: String) async throws {
        if preparedModel == id, let preparation { try await preparation.value; return }
        let previous = preparation
        ready = false
        status = "모델 준비 중…"
        let task = Task { [speech] in
            // Model switches do not overlap with a previous load.
            _ = try? await previous?.value
            try Task.checkCancellation()
            try await speech.prepare(id)
        }
        preparedModel = id
        preparation = task
        do { try await task.value; if preparedModel == id { ready = true } }
        catch { if preparedModel == id { preparation = nil; preparedModel = nil }; throw error }
    }

    func download(modelID: String, completion: @escaping (String?) -> Void) {
        guard modelDownload == nil else { return }
        downloadProgress = 0
        status = "모델 다운로드 중"
        modelDownload = Task { [self] in
            defer { modelDownload = nil; downloadProgress = nil }
            do {
                try await engine.download(modelID: modelID) { [weak self] value in
                    Task { @MainActor in self?.downloadProgress = value }
                }
                installed = true
                if recordingToken == nil { try await prepare(modelID) }
                status = "모델 설치됨"
                completion(nil)
            } catch {
                status = Task.isCancelled ? "다운로드 취소됨" : error.localizedDescription
                completion(Task.isCancelled ? nil : error.localizedDescription)
            }
        }
    }
    func cancelDownload() { modelDownload?.cancel() }
    func downloadSummary(_ model: LocalSummaryModel, completion: @escaping (String?) -> Void) {
        guard summaryDownload == nil else { return }
        summaryProgress = 0
        summaryDownload = Task { [self] in
            defer { summaryDownload = nil; summaryProgress = nil }
            do {
                try await summary.install(model) { [weak self] value in Task { @MainActor in self?.summaryProgress = value } }
                summaryInstalled = true
                completion(nil)
            } catch { completion(Task.isCancelled ? nil : error.localizedDescription) }
        }
    }
    func cancelSpeakerDownload() { speakerDownload?.cancel() }
    func cancelSummaryDownload() { summaryDownload?.cancel() }
    func downloadSpeakers(completion: @escaping (String?) -> Void) {
        guard speakerDownload == nil else { return }
        speakerProgress = 0
        speakerDownload = Task { [self] in
            defer { speakerDownload = nil; speakerProgress = nil }
            do {
                try await speakers.install { [weak self] value in Task { @MainActor in self?.speakerProgress = value } }
                speakerInstalled = true
                completion(nil)
            } catch { completion(Task.isCancelled ? nil : error.localizedDescription) }
        }
    }

    /// Capture invokes this callback only on its separate PCM reader queue. Backpressure
    /// stalls that reader, never the audio writer. The on-disk original is the bounded spool.
    func begin(id: UUID, modelID: String?, language: String, source: AudioSource = .microphone,
               publish: @escaping ([TranscriptSegment]) -> Void) -> @Sendable (CapturedAudioChunk) -> Void {
        recordingToken = id
        inputGate.cancel()
        inputGate = PCMDeliveryGate()
        let gate = inputGate
        sessions = [:]; confirmed = [:]; provisional = [:]; speechFailure = nil
        retryAfter = [:]; earliestGap = nil; confirmedThrough = [:]
        expectedSources = source == .mixed ? [.microphone, .system] : [source]
        self.publish = publish
        sessionModel = modelID ?? ""
        sessionLanguage = language
        captionStatus = installed ? "듣고 있습니다…" : "모델 다운로드 필요 · 원본 녹음은 저장됩니다"
        return { [weak self] chunk in
            assert(!Thread.isMainThread, "Capture PCM must be delivered off the main thread")
            let done = DispatchSemaphore(value: 0)
            guard gate.register(done) else { return }
            Task { @MainActor in
                defer { done.signal(); gate.remove(done) }
                await self?.consume(chunk, id: id)
            }
            done.wait()
        }
    }

    private func consume(_ chunk: CapturedAudioChunk, id: UUID) async {
        guard recordingToken == id, chunk.start >= retryAfter[chunk.source, default: 0] else { return }
        let modelID = sessionModel, language = sessionLanguage
        do {
            let session: any LocalCaptionStreaming
            if let existing = sessions[chunk.source] { session = existing }
            else {
                guard !modelID.isEmpty, await speech.installed(modelID) else {
                    throw SiftUIError.message("설정에서 전사 모델을 다운로드해 주세요. 원본 녹음은 계속 저장됩니다.")
                }
                guard recordingToken == id else { return }
                if !ready { setCaptionStatus("녹음 중 · 전사 모델 준비 중…") }
                try await prepare(modelID)
                guard recordingToken == id else { return }
                session = try await speech.makeSession(modelID, language)
                guard recordingToken == id else { return }
                sessions[chunk.source] = session
            }
            let update = try await session.append(samples: chunk.samples, startTime: chunk.start)
            guard recordingToken == id else { return }
            if let update {
                confirmed[chunk.source, default: []] += update.confirmed
                provisional[chunk.source] = update.provisional
                confirmedThrough[chunk.source] = update.confirmedThrough ?? confirmed[chunk.source]?.last?.end ?? 0
                publish?(segments)
            }
            setCaptionStatus("기기 내 실시간 전사")
        } catch {
            guard recordingToken == id else { return }
            speechFailure = error.localizedDescription
            let gap = confirmedThrough[chunk.source] ?? confirmed[chunk.source]?.last?.end ?? 0
            earliestGap = min(earliestGap ?? gap, gap)
            retryAfter[chunk.source] = chunk.start + 2
            sessions[chunk.source] = nil
            setCaptionStatus("전사 다시 시도 중 · \(error.localizedDescription)")
        }
    }

    private func setCaptionStatus(_ value: String) {
        if captionStatus != value { captionStatus = value }
    }

    /// Detach the live consumer immediately. Capture can save originals without waiting
    /// for a model call; the unconfirmed tail is finalized later from the saved audio.
    func endLive() -> (segments: [TranscriptSegment], finalizeFrom: Double, warning: String?) {
        let result = segments
        let frontier = expectedSources.map { confirmedThrough[$0] ?? confirmed[$0]?.last?.end ?? 0 }.min() ?? 0
        var cut = max(0, min(frontier, earliestGap ?? frontier))
        // A cross-source frontier can bisect a committed utterance. Back up across
        // overlapping turns until the retained prefix contains only complete speech.
        for row in result.reversed() where row.start < cut && row.end > cut {
            cut = max(0, row.start)
        }
        recordingToken = nil
        inputGate.cancel()
        publish = nil
        sessions = [:]
        setCaptionStatus("남은 전사 정리 중…")
        return (result, cut, speechFailure)
    }

    /// Invoke after CaptureController.stop has drained its PCM reader.
    func finish() async -> (segments: [TranscriptSegment], warning: String?) {
        for (source, session) in sessions {
            do {
                let update = try await session.finish()
                confirmed[source, default: []] += update.confirmed
                provisional[source] = update.provisional
            } catch { speechFailure = error.localizedDescription }
        }
        let result = segments
        recordingToken = nil; sessions = [:]; publish = nil
        captionStatus = speechFailure ?? "로컬 전사 저장됨"
        return (result, speechFailure)
    }
    func abandon() {
        recordingToken = nil; inputGate.cancel(); sessions = [:]; publish = nil
        captionStatus = "녹음을 시작하면 실시간 자막이 표시됩니다."
    }
}

/// Cancellation releases the capture reader even while Core ML is still returning.
private final class PCMDeliveryGate: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var pending: [DispatchSemaphore] = []
    func register(_ semaphore: DispatchSemaphore) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return false }
        pending.append(semaphore)
        return true
    }
    func remove(_ semaphore: DispatchSemaphore) {
        lock.lock(); defer { lock.unlock() }
        pending.removeAll { $0 === semaphore }
    }
    func cancel() {
        lock.lock()
        closed = true
        let waiting = pending
        pending = []
        lock.unlock()
        waiting.forEach { $0.signal() }
    }
}
