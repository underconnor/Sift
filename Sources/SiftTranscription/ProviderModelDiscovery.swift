import Foundation
import SiftCore

/// Read-only provider metadata. Only models implemented and priced by Sift can become choices.
public enum ProviderModelDiscovery {
    private struct ModelPage: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
        let has_more: Bool?
        let last_id: String?
    }
    private struct DeepgramPage: Decodable {
        struct Model: Decodable { let canonical_name: String; let batch: Bool?; let multilingual: Bool? }
        let stt: [Model]
    }

    public static func available(provider: CloudProvider, apiKey: String?) async throws -> [CloudPreset] {
        try await available(provider: provider, apiKey: apiKey, transport: { try await ProviderHTTP.send($0) })
    }

    static func available(provider: CloudProvider, apiKey: String?, transport: TranscriptionService.Transport) async throws -> [CloudPreset] {
        let endpoint: String
        switch provider {
        case .openAI: endpoint = "https://api.openai.com/v1/models"
        case .anthropic: endpoint = "https://api.anthropic.com/v1/models"
        case .deepgram: endpoint = "https://api.deepgram.com/v1/models"
        }
        var components = URLComponents(string: endpoint)!
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        switch provider {
        case .openAI: request.setValue("Bearer " + (try ProviderHTTP.key(apiKey ?? "")), forHTTPHeaderField: "Authorization")
        case .anthropic:
            request.setValue(try ProviderHTTP.key(apiKey ?? ""), forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            components.queryItems = [URLQueryItem(name: "limit", value: "1000")]
        case .deepgram: break // This public model metadata endpoint needs no key.
        }

        var ids = Set<String>()
        var cursors = Set<String>()
        let presets = CloudCatalog.presets.filter { $0.provider == provider }
        for _ in 0..<16 {
            try Task.checkCancellation()
            request.url = components.url
            let (data, response) = try await transport(request)
            guard (200..<300).contains(response.statusCode) else { throw ProviderError.http(response.statusCode) }
            let decoder = JSONDecoder()
            if provider == .deepgram {
                let page = try decoder.decode(DeepgramPage.self, from: data)
                let nova = page.stt.filter { $0.batch == true && ($0.canonical_name == "nova-3-general" || $0.canonical_name == "nova-3") }
                return presets.filter { preset in
                    if preset.id == "nova-3" { return !nova.isEmpty }
                    return preset.id == "nova-3-multilingual" && nova.contains { $0.multilingual == true }
                }
            }
            let page = try decoder.decode(ModelPage.self, from: data)
            ids.formUnion(page.data.map(\.id))
            if provider != .anthropic || page.has_more != true {
                return presets.filter { preset in
                    if preset.id == "sift-dual-pass" { return ids.contains("gpt-4o-transcribe-diarize") && ids.contains("gpt-transcribe") }
                    return ids.contains(preset.modelID)
                }
            }
            guard let cursor = page.last_id, !cursor.isEmpty, cursor.utf8.count <= 256, cursors.insert(cursor).inserted else {
                throw ProviderError.invalidResponse
            }
            components.queryItems = [URLQueryItem(name: "limit", value: "1000"), URLQueryItem(name: "after_id", value: cursor)]
        }
        throw ProviderError.invalidResponse
    }
}
