import Foundation
import SiftCore

extension TranscriptionService {
    func deepgram(part: AudioPart, preset: CloudPreset, languages: [String], key: String) async throws -> [TranscriptSegment] {
        var endpoint = URLComponents(string: "https://api.deepgram.com/v1/listen")!
        var options = [
            URLQueryItem(name: "model", value: preset.modelID), .init(name: "diarize_model", value: "v2"),
            .init(name: "utterances", value: "true"), .init(name: "smart_format", value: "true"), .init(name: "mip_opt_out", value: "true")
        ]
        if preset.id == "nova-3-multilingual" {
            options.append(.init(name: "language", value: "multi"))
            options += languages.map { .init(name: "language_hint", value: $0) }
        } else if let language = languages.first {
            guard languages.count == 1 else { throw ProviderError.language }
            options.append(.init(name: "language", value: language))
        } else {
            options.append(.init(name: "detect_language", value: "true"))
        }
        endpoint.queryItems = options
        var request = URLRequest(url: endpoint.url!)
        request.httpMethod = "POST"
        request.setValue("Token " + (try ProviderHTTP.key(key)), forHTTPHeaderField: "Authorization")
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        request.httpBody = part.wav
        let data = try await response(to: request, modelID: preset.modelID, seconds: part.duration)
        struct Span: Decodable { let start, end: Double; let transcript: String; let speaker: Int? }
        struct Alternative: Decodable { let transcript: String }
        struct Channel: Decodable { let alternatives: [Alternative] }
        struct Results: Decodable { let utterances: [Span]; let channels: [Channel] }
        struct Reply: Decodable { let results: Results }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw ProviderError.invalidResponse }
        let rows: [TranscriptSegment] = try reply.results.utterances.compactMap { item in
            guard item.start >= 0, item.end >= item.start, item.start <= part.duration + 0.05, item.end <= part.duration + 1,
                  item.speaker.map({ $0 >= 0 }) ?? true else { throw ProviderError.invalidResponse }
            guard !item.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return TranscriptSegment(start: part.start + min(item.start, part.duration), end: part.start + min(item.end, part.duration),
                                     speakerID: item.speaker.map { "part-\(part.index + 1):\($0)" },
                                     speakerName: item.speaker.map { "구간 \(part.index + 1) · 화자 \($0)" }, text: item.transcript)
        }
        guard !rows.isEmpty || reply.results.channels.allSatisfy({ $0.alternatives.allSatisfy { $0.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } })
        else { throw ProviderError.invalidResponse }
        return rows
    }

    static var summarySchema: [String: Any] {
        ["type": "object", "properties": ["summary": ["type": "string"], "title": ["type": "string"]],
         "required": ["summary", "title"], "additionalProperties": false]
    }

    static func anthropicPayload(modelID: String, instructions: String, input: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "model": modelID, "system": instructions, "max_tokens": 4096,
            "messages": [["role": "user", "content": input]],
            "output_config": ["format": ["type": "json_schema", "schema": summarySchema]]
        ])
    }

    func anthropicSummary(modelID: String, body: Data, key: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue(try ProviderHTTP.key(key), forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let data = try await response(to: request, modelID: modelID, summaryProvider: .anthropic)
        struct Block: Decodable { let type: String; let text: String? }
        struct Reply: Decodable { let type, role, stop_reason: String; let content: [Block] }
        guard let result = try? JSONDecoder().decode(Reply.self, from: data),
              result.type == "message", result.role == "assistant" else { throw ProviderError.invalidResponse }
        if result.stop_reason == "refusal" { throw ProviderError.refused }
        guard result.stop_reason == "end_turn" else { throw ProviderError.incomplete }
        return result.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
    }
}
