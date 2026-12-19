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

    func download(modelID: String, completion: @escaping (Error?) -> Void) {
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
                completion(Task.isCancelled ? nil : error)
            }
        }
    }
    func cancelDownload() { modelDownload?.cancel() }
    func downloadSummary(_ model: LocalSummaryModel, completion: @escaping (Error?) -> Void) {
        guard summaryDownload == nil else { return }
        summaryProgress = 0
        summaryDownload = Task { [self] in
            defer { summaryDownload = nil; summaryProgress = nil }
            do {
                try await summary.install(model) { [weak self] value in Task { @MainActor in self?.summaryProgress = value } }
                summaryInstalled = true
                completion(nil)
            } catch { completion(Task.isCancelled ? nil : error) }
        }
    }
    func cancelSpeakerDownload() { speakerDownload?.cancel() }
    func cancelSummaryDownload() { summaryDownload?.cancel() }
    func downloadSpeakers(completion: @escaping (Error?) -> Void) {
        guard speakerDownload == nil else { return }
        speakerProgress = 0
        speakerDownload = Task { [self] in
            defer { speakerDownload = nil; speakerProgress = nil }
            do {
                try await speakers.install { [weak self] value in Task { @MainActor in self?.speakerProgress = value } }
                speakerInstalled = true
                completion(nil)
            } catch { completion(Task.isCancelled ? nil : error) }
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

extension LocalWorkspaceController {
    static func displayError(_ error: Error, language: InterfaceLanguage) -> String {
        guard language.resolvedCode == "en" else { return displayMessage(error.localizedDescription, language: language) }
        if let error = error as? LocalSpeakerError {
            switch error {
            case .unsupported: return "On-device speaker identification requires Apple silicon and macOS 15 or later."
            case .modelMissing: return "Download the speaker model in Settings."
            case .downloadFailed: return "Could not download the speaker model. Check your network connection."
            case .integrityFailed: return "Could not verify the speaker model files. Download the model again."
            case .helperMissing: return "The speaker identification tool is missing from the app."
            case .unreadableAudio: return "Could not read the audio for speaker identification."
            case .audioTooLarge: return "This recording is too large to identify speakers in one pass on this Mac."
            case .inferenceFailed: return "On-device speaker identification could not finish."
            case .invalidOutput: return "Could not read the speaker identification results."
            }
        }
        if let error = error as? LocalSummaryError {
            switch error {
            case .emptyTranscript: return "There is no transcript to summarize."
            case .transcriptTooLong: return "This transcript is too long to summarize in one pass. Split it into sections."
            case .modelMissing: return "Install the selected summary model first."
            case .checksum: return "The downloaded model failed verification. Download it again."
            case .runtimeMissing: return "The local summary tool is missing. Reinstall Sift."
            case .invalidOutput: return "The model did not return a complete title and summary. Try again."
            case let .download(status): return "Could not download the summary model (HTTP \(status))."
            case let .inference(code): return "The summary tool stopped (exit code \(code)). Check available memory and the installed model."
            case let .diskSpace(required, available):
                let size = ByteCountFormatStyle(style: .file, locale: language.locale)
                return "Insufficient space for the summary model. Required: \(size.format(required)). Available: \(size.format(available))."
            }
        }
        return displayMessage(error.localizedDescription, language: language)
    }

    /// Interprets Sift-owned status and diagnostic strings at display time. Saved
    /// diagnostics and error details from the OS or an inference engine stay intact.
    static func displayMessage(_ message: String, language: InterfaceLanguage) -> String {
        let english = language.resolvedCode == "en"
        if message.contains("\n") {
            return message.components(separatedBy: "\n").map { displayMessage($0, language: language) }.joined(separator: "\n")
        }
        for (korean, translation) in diagnosticPrefixes {
            let source = english ? korean : translation
            if message.hasPrefix(source) {
                let detail = String(message.dropFirst(source.count))
                return (english ? translation : korean) + displayMessage(detail, language: language)
            }
        }
        if let known = (english ? englishMessages[message] : koreanMessages[message]) { return known }
        if english {
            let patterns: [(String, (String, String) -> String)] = [
                (#"^부분 전사입니다\. 구간 ([0-9]+)부터 완료하지 못했습니다\. (.*)$"#, { "Partial transcript. Could not finish from part \($0). " + displayMessage($1, language: language) }),
                (#"^구간 ([0-9]+)의 용어 참고 전사 실패\. (.*)$"#, { "Reference transcription failed for part \($0). " + displayMessage($1, language: language) }),
                (#"^구간 ([0-9]+)의 용어 참고 전사에서 텍스트가 반환되지 않았습니다\.(.*)$"#, { "No reference text was returned for part \($0)." + $1 }),
                (#"^구간 ([0-9]+)의 화자 전사에서 텍스트가 반환되지 않았습니다\. 용어 참고 전사를 확인해 주세요\.(.*)$"#, { "No speaker transcript was returned for part \($0). Check the reference transcript." + $1 })
            ]
            for (pattern, format) in patterns {
                if let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
                   let first = Range(match.range(at: 1), in: message), let second = Range(match.range(at: 2), in: message) {
                    return format(String(message[first]), String(message[second]))
                }
            }
        }
        return message
    }

    private static let diagnosticPrefixes = [
        ("검색 색인에 접근하지 못했습니다 (SQLite ", "Could not access the search index (SQLite "),
        ("서비스 인증 또는 모델 접근 권한을 확인해 주세요 (HTTP ", "Check provider authentication and model access (HTTP "),
        ("서비스 요청이 실패했습니다 (HTTP ", "The provider request failed (HTTP "),
        ("전사 다시 시도 중 · ", "Retrying transcription · "),
        ("마이크 실시간 전사 입력을 전달하지 못했습니다. 원본은 별도로 보존됩니다. ", "Microphone input could not reach live transcription. The original audio was kept. "),
        ("시스템 오디오 실시간 전사 입력을 전달하지 못했습니다. 원본은 별도로 보존됩니다. ", "System audio could not reach live transcription. The original audio was kept. "),
        ("시스템 오디오 녹음이 중단되었습니다. ", "System audio capture stopped. "),
        ("오디오 녹음에 실패했습니다. ", "Audio capture failed. "),
        ("모델 서버에서 파일을 받을 수 없습니다 (HTTP ", "Could not download the file from the model server (HTTP ")
    ]

    private static let englishMessages: [String: String] = [
        "이번 달 API 사용 기록이 저장 용량에 도달해 추가 전송을 중지했습니다.": "API requests are blocked because this month’s usage log has reached its storage limit.",
        "저장된 키를 사용할 수 없습니다. 설정의 API 연결 및 사용량에서 기존 키를 연결하거나 키를 다시 저장해 주세요.": "Reconnect your previous API key or save a new one in Settings → API & usage.",
        "이번 달 API 호출 한도에 도달했습니다. 설정에서 호출 한도를 변경할 수 있습니다.": "Monthly API call limit reached. You can change the limit in Settings.",
        "API 사용 기록의 값이 올바르지 않습니다.": "The API usage record contains an invalid value.",
        "서비스의 입력 길이 한도를 초과했습니다. 참고 자료를 제외하거나 전사를 줄여 주세요 (HTTP 400).": "The summary exceeds the provider’s input limit. Remove references or shorten the transcript (HTTP 400).",
        "서비스가 요약 출력 형식을 거절했습니다. 설정에서 다른 요약 모델을 선택해 주세요 (HTTP 400).": "The provider rejected the summary output format. Choose another summary model in Settings (HTTP 400).",
        "서비스가 선택한 요약 모델을 거절했습니다. 설정에서 모델 목록을 새로고침해 주세요 (HTTP 400).": "The provider rejected the selected summary model. Refresh the model list in Settings (HTTP 400).",
        "서비스가 요약 요청을 거절했습니다. 지원 문의 시 선택한 모델 이름과 HTTP 400을 알려 주세요.": "The provider rejected the summary request. Include the selected model name and HTTP 400 when contacting support.",
        "서비스 응답을 받았지만 사용 내역을 갱신하지 못했습니다. 이 요청은 호출 횟수에 포함됩니다.": "The provider responded but usage could not be updated. This attempt still counts toward your limit.",
        "이번 달 Sift 예상 사용액이 예산을 초과하여 요청을 보내지 않았습니다.": "The request was not sent because it would exceed this month's estimated Sift budget.",
        "예상 비용 또는 월 예산을 확인해 주세요.": "Check the estimated cost or monthly budget.",
        "사용 내역을 확인할 수 없어 비용이 발생하는 요청을 중지했습니다.": "Paid requests are blocked because usage history could not be verified.",
        "서비스 응답을 받았지만 사용 내역을 갱신하지 못했습니다. 예약한 예상 금액을 유지합니다.": "The response arrived, but usage history could not be updated. The reserved estimate is still counted.",
        "자료 용어를 참고한 결과를 용어 검토에 저장했습니다. 원문과 대조해 주세요.": "Saved the reference-conditioned transcript separately. Compare it with the original.",
        "작은 목소리를 확인하기 위해 말소리 검출 없이 다시 전사했습니다. 잡음이 글자로 나타날 수 있습니다.": "Transcribed without speech detection to include quiet voices. Noise may appear as text.",
        "새 녹음을 우선하기 위해 이전 AI 처리를 중단했습니다. 필요하면 다시 실행해 주세요.": "Previous processing stopped to prioritize a new recording. Run it again if needed.",
        "검색 색인 형식을 읽지 못했습니다. 색인을 지운 뒤 다시 생성하세요.": "The search index format could not be read. Remove it and rebuild.",
        "유효한 API 키를 입력해 주세요.": "Enter a valid API key.",
        "지원하지 않는 전사 모델입니다.": "This transcription model is unsupported.",
        "언어는 자동 감지 또는 두 글자 언어 코드로 지정해 주세요.": "Choose automatic language detection or a two-letter language code.",
        "서비스 응답에서 예상한 텍스트 또는 시간 정보를 읽을 수 없습니다.": "The provider response did not contain valid text or timestamps.",
        "하나의 오디오 트랙이 있는 파일을 디코딩할 수 없습니다.": "Could not decode a file containing one audio track.",
        "사용할 수 있는 전사 텍스트가 없습니다.": "No transcript text is available.",
        "요약할 전사가 요청 크기 한도를 초과했습니다.": "The transcript exceeds the summary request size limit.",
        "서비스가 요약 요청을 거절했습니다.": "The provider refused the summary request.",
        "서비스가 요약을 끝내기 전에 응답이 종료되었습니다.": "The provider response ended before the summary was complete.",
        "서비스 모델이나 엔드포인트를 사용할 수 없습니다 (HTTP 404).": "The provider model or endpoint is unavailable (HTTP 404).",
        "서비스 요청 한도 또는 결제 한도에 도달했습니다 (HTTP 429).": "The provider request or billing limit was reached (HTTP 429).",
        "Deepgram 모델 개선에서 이 요청을 제외했습니다. 계정에 따라 표시된 기본 예상 요금과 다를 수 있습니다.": "This request opted out of Deepgram model improvement. Your account's rate may differ from the base estimate.",
        "이 전사 방식은 참고 자료를 전송하지 않습니다.": "This transcription method does not send reference material.",
        "선택한 기본 전사 모델은 복수 언어 힌트를 지원하지 않아 음성에서 언어를 감지합니다.": "This model does not support multiple language hints and will detect the spoken language.",
        "화자 전사 모델은 자료 참고를 지원하지 않아 오디오만 전송했습니다.": "This speaker model does not support references; only audio was sent.",
        "전사를 취소했습니다. 응답이 도착한 구간만 보관했습니다.": "Transcription cancelled. Parts already received were kept.",
        "화자 표시는 각 업로드 구간 안에서만 유효합니다. 구간이 다르면 같은 화자인지 확인할 수 없습니다.": "Speaker labels apply within each uploaded part. Identities are not matched across parts.",
        "네트워크 요청이 실패했습니다.": "The network request failed.",
        "오디오 처리 또는 네트워크 요청이 실패했습니다.": "Audio processing or the network request failed.",
        "모델 확인 중": "Checking models",
        "로컬 전사": "On-device transcription",
        "설치됨": "Installed",
        "모델 설치됨": "Model installed",
        "모델 준비 중…": "Preparing model…",
        "모델 다운로드 중": "Downloading model",
        "모델 다운로드 필요": "Model download required",
        "실시간 전사 준비됨": "Ready for live transcription",
        "다운로드 취소됨": "Download canceled",
        "듣고 있습니다…": "Listening…",
        "모델 다운로드 필요 · 원본 녹음은 저장됩니다": "Model download required · Original audio is being saved",
        "설정에서 전사 모델을 다운로드해 주세요. 원본 녹음은 계속 저장됩니다.": "Download a transcription model in Settings. Your original audio is still being saved.",
        "녹음 중 · 전사 모델 준비 중…": "Recording · Preparing transcription model…",
        "기기 내 실시간 전사": "On-device live transcription",
        "남은 전사 정리 중…": "Finishing the transcript…",
        "로컬 전사 저장됨": "On-device transcript saved",
        "녹음을 시작하면 실시간 자막이 표시됩니다.": "Start a recording to see live captions.",
        LocalFinalizationIssue.emptyTail.message: "No speech was recognized in the remaining audio. Your live transcript was kept. Check it against the recording.",
        LocalFinalizationIssue.cancelled.message: "Transcription of the remaining audio was canceled. Your recording and live transcript were kept.",
        LocalFinalizationIssue.missingModel.message: "Install a transcription model to transcribe the saved recording.",
        "설정에서 전사 모델을 먼저 다운로드해 주세요.": "Download a transcription model in Settings first.",
        "인식한 음성이 없습니다. 원본과 기존 전사를 보관했습니다.": "No speech was recognized. Your recording and existing transcript were kept.",
        "전체 녹음을 담은 오디오가 필요합니다. 원본 트랙은 보관되어 있습니다.": "A complete audio track is required. Your original tracks were kept.",
        "지원하지 않는 로컬 전사 모델입니다.": "This on-device transcription model is unsupported.",
        "설정에서 선택한 로컬 모델을 먼저 다운로드해 주세요.": "Download the selected on-device model in Settings first.",
        "모델 파일 또는 토크나이저가 손상되었습니다. 모델을 다시 다운로드해 주세요.": "The model or tokenizer is damaged. Download the model again.",
        "다른 로컬 모델 작업이 진행 중입니다.": "Another on-device model task is in progress.",
        "유효한 16 kHz 오디오 또는 녹음 시간을 읽을 수 없습니다.": "Could not read the 16 kHz audio or its timestamp.",
        "이미 종료된 실시간 전사 세션입니다.": "This live transcription session has ended.",
        "녹음 설정에서 지원하는 전사 언어를 선택해 주세요.": "Choose a supported transcription language in Recording settings.",
        "로컬 모델을 설치할 디스크 공간이 부족합니다.": "There is not enough disk space to install the on-device model.",
        "마이크 구성이 변경되어 녹음이 중단되었습니다. 입력 장치를 확인해 주세요.": "Recording stopped because the microphone configuration changed. Check the input device.",
        "시스템 오디오 채널 형식이 변경되어 녹음을 중단했습니다.": "Recording stopped because the system audio channel format changed.",
        "시스템 오디오 입력 버퍼의 형식이나 크기가 변경되어 녹음을 중단했습니다.": "Recording stopped because the system audio buffer format or size changed.",
        "시스템 오디오 입력을 저장하는 속도가 부족해 녹음을 중단했습니다. 앞부분은 보존됩니다.": "Recording stopped because system audio could not be saved fast enough. Earlier audio was kept.",
        "시스템 오디오 장치 형식이 변경되어 녹음을 중단했습니다.": "Recording stopped because the system audio device format changed.",
        "마이크 입력을 제때 저장하지 못했습니다. 앞부분은 보존됩니다.": "Recording could not keep up with microphone input. Earlier audio was retained.",
        "입력 시각이 녹음 시간 범위를 벗어났습니다.": "An input timestamp was outside the recording clock.",
        "저장된 오디오의 끝부분을 읽을 수 없습니다.": "Could not read the end of the saved audio.",
        "입력의 샘플레이트를 16 kHz로 변환할 수 없습니다.": "Could not convert the input sample rate to 16 kHz.",
        "녹음한 PCM 트랙의 형식이 변경되었습니다.": "The recorded PCM track format changed.",
        "읽기용 PCM 버퍼를 만들 수 없습니다.": "Could not allocate a buffer to read PCM audio.",
        "모노 PCM 버퍼를 만들 수 없습니다.": "Could not allocate a mono PCM buffer.",
        "PCM 변환에 실패했습니다.": "PCM conversion failed."
    ]

    private static let koreanMessages = Dictionary(uniqueKeysWithValues: englishMessages.map { ($0.value, $0.key) })
}
