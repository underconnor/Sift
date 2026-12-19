import Foundation
import SiftCore
import os

public struct CloudSummaryResult: Sendable {
    public let summary: String
    public let generatedTitle: String?
    public let warnings: [String]
}

public struct CloudInferenceService: Sendable {
    /// Preflight only. The ledger enforces the cap against actual attempts, including retries.
    public static func expectedCalls(preset: CloudPreset, seconds: Double) -> Int {
        guard preset.kind == .transcription, seconds.isFinite, seconds > 0 else { return 1 }
        let chunks = ceil(seconds / Double(AudioParts.maximumSeconds))
        return Int(exactly: chunks * (preset.id == "sift-dual-pass" ? 2 : 1)) ?? Int.max
    }

    private let ledger: CloudUsageLedger
    private let preferences: CloudPreferences
    private let transport: TranscriptionService.Transport
    private let chunkSeconds: Int

    public init(ledger: CloudUsageLedger, preferences: CloudPreferences) {
        self.init(ledger: ledger, preferences: preferences, chunkSeconds: AudioParts.maximumSeconds) { try await ProviderHTTP.send($0) }
    }
    init(ledger: CloudUsageLedger, preferences: CloudPreferences, chunkSeconds: Int,
         transport: @escaping TranscriptionService.Transport) {
        self.ledger = ledger
        self.preferences = preferences
        self.chunkSeconds = chunkSeconds
        self.transport = transport
    }
    private func service(_ id: UUID, _ presetID: String, _ kind: CloudTaskKind) throws -> TranscriptionService {
        guard preferences.isValid, let preset = CloudCatalog.preset(id: presetID), preset.kind == kind else { throw ProviderError.model }
        let meter = CloudRequestMeter(ledger: ledger, recordingID: id, preset: preset,
                                      callLimit: preferences.monthlyCallLimit)
        return TranscriptionService(summaryModelID: preset.modelID, chunkSeconds: chunkSeconds, billing: meter, transport: transport)
    }
    public func transcribe(audioURL: URL, recordingID: UUID, presetID: String, language: String,
                           context: String = "", apiKey: String) async throws -> TranscriptionResult {
        let service = try service(recordingID, presetID, .transcription)
        var result = try await service.transcribeDetailed(audioURL: audioURL,
            configuration: .init(modelID: presetID, language: language, context: context, apiKey: apiKey))
        result.warnings += service.billing?.warnings ?? []
        return result
    }
    public static func estimatedSummaryUSD(presetID: String, segments: [TranscriptSegment], context: String = "",
                                           speakerLanguage: InterfaceLanguage = .ko, style: SummaryStyle = .standard) throws -> Double {
        guard let preset = CloudCatalog.preset(id: presetID), preset.kind == .summary else { throw ProviderError.model }
        let body = try TranscriptionService.summaryPayload(segments: segments, context: context, provider: preset.provider,
                                                           modelID: preset.modelID, structured: true, speakerLanguage: speakerLanguage, style: style)
        return preset.estimatedUSD(audioSeconds: 0, inputBytes: body.count)
    }
    public func summarize(recordingID: UUID, presetID: String, segments: [TranscriptSegment], context: String = "",
                          speakerLanguage: InterfaceLanguage = .ko, apiKey: String, style: SummaryStyle = .standard) async throws -> CloudSummaryResult {
        let service = try service(recordingID, presetID, .summary)
        let raw = try await service.summaryText(
            segments: segments, context: context, speakerLanguage: speakerLanguage, apiKey: apiKey, structured: true, style: style)
        struct Output: Decodable { let summary: String; let title: String? }
        guard let value = try? JSONDecoder().decode(Output.self, from: Data(raw.utf8)) else { throw ProviderError.invalidResponse }
        let summary = value.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = value.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { throw ProviderError.empty }
        return CloudSummaryResult(summary: summary, generatedTitle: title.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }, warnings: service.billing?.warnings ?? [])
    }
}

struct CloudRequestMeter: Sendable {
    let ledger: CloudUsageLedger
    let recordingID: UUID
    let preset: CloudPreset
    let callLimit: Int?
    private let reconciliationFailed = OSAllocatedUnfairLock(initialState: false)
    init(ledger: CloudUsageLedger, recordingID: UUID, preset: CloudPreset, callLimit: Int?) {
        self.ledger = ledger
        self.recordingID = recordingID
        self.preset = preset
        self.callLimit = callLimit
    }
    var warnings: [String] {
        reconciliationFailed.withLock { failed in
            failed ? ["서비스 응답을 받았지만 사용 내역을 갱신하지 못했습니다. 이 요청은 호출 횟수에 포함됩니다."] : []
        }
    }
    private func settle(id: UUID, status: CloudUsageStatus, estimatedUSD: Double? = nil, audioSeconds: Double? = nil,
                        inputTokens: Int? = nil, outputTokens: Int? = nil, reservedAt: Date) {
        do {
            try ledger.settle(id: id, status: status, estimatedUSD: estimatedUSD, audioSeconds: audioSeconds,
                              inputTokens: inputTokens, outputTokens: outputTokens, reservedAt: reservedAt)
        } catch {
            // The durable reservation still counts. A bookkeeping failure must not discard received speech.
            reconciliationFailed.withLock { $0 = true }
        }
    }

    func send(_ request: URLRequest, modelID: String, seconds: Double?, transport: TranscriptionService.Transport) async throws -> (Data, HTTPURLResponse) {
        // A dual-pass request is priced at the rate for the individual model actually invoked.
        let rate = preset.id == "sift-dual-pass" ? CloudCatalog.preset(id: modelID) : preset
        guard let rate else { throw ProviderError.model }
        let reservedAt = Date()
        let cost = rate.estimatedUSD(audioSeconds: seconds ?? 0, inputBytes: request.httpBody?.count ?? 0)
        try Task.checkCancellation()
        let id = try ledger.reserve(recordingID: recordingID, preset: preset, modelID: modelID, estimatedUSD: cost,
                                    callLimit: callLimit, audioSeconds: seconds, at: reservedAt)
        let reply: (Data, HTTPURLResponse)
        do { reply = try await transport(request) }
        catch {
            settle(id: id, status: .uncertain, reservedAt: reservedAt)
            throw error
        }
        guard (200..<300).contains(reply.1.statusCode) else {
            // A failure response does not establish whether a provider did bill this attempt.
            settle(id: id, status: .uncertain, reservedAt: reservedAt)
            return reply
        }
        let json = (try? JSONSerialization.jsonObject(with: reply.0)) as? [String: Any]
        let usage = json?["usage"] as? [String: Any]
        if rate.kind == .summary, let input = usage?["input_tokens"] as? Int, let output = usage?["output_tokens"] as? Int,
           input >= 0, output >= 0 {
            let details = usage?["input_tokens_details"] as? [String: Any]
            let cached = min(input, max(0, details?["cached_tokens"] as? Int ?? 0))
            let written = min(input - cached, max(0, details?["cache_write_tokens"] as? Int ?? 0))
            let inputDiscount = rate.id == "gpt-6.2-sol" ? 0.05 : 0.10
            let weighted = Double(input - cached - written) + Double(cached) * inputDiscount + Double(written) * 1.25
            let longContext = input > 272_000 && ["gpt-6.2-sol", "gpt-6-luna"].contains(rate.id)
            let adjusted = (weighted * rate.inputRate * (longContext ? 2 : 1) + Double(output) * rate.outputRate * (longContext ? 1.5 : 1)) / 1_000_000
            settle(id: id, status: .reported, estimatedUSD: adjusted, inputTokens: input, outputTokens: output, reservedAt: reservedAt)
        } else if let seconds, let duration = reportedDuration(json: json, usage: usage), duration.isFinite, duration >= 0,
                  duration > 0 || seconds == 0 {
            settle(id: id, status: .reported, estimatedUSD: rate.estimatedUSD(audioSeconds: duration, inputBytes: 0),
                              audioSeconds: duration, reservedAt: reservedAt)
        } else {
            settle(id: id, status: .estimated, reservedAt: reservedAt)
        }
        return reply
    }
    private func reportedDuration(json: [String: Any]?, usage: [String: Any]?) -> Double? {
        if preset.provider == .deepgram { return (json?["metadata"] as? [String: Any])?["duration"] as? Double }
        return usage?["seconds"] as? Double
    }
}
