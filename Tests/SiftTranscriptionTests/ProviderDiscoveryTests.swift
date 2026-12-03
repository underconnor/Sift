import Foundation
import SiftCore
import XCTest
@testable import SiftTranscription

final class ProviderDiscoveryTests: XCTestCase {
    private static func reply(_ request: URLRequest, _ json: String, status: Int = 200) -> (Data, HTTPURLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func testOpenAIListsOnlyRoutablePresetsAndChecksBothDualPassDependencies() async throws {
        let result = try await ProviderModelDiscovery.available(provider: .openAI, apiKey: "fixture") { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/models")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            return Self.reply(request, #"{"data":[{"id":"gpt-6-luna"},{"id":"unknown"},{"id":"gpt-transcribe"}]}"#)
        }
        XCTAssertEqual(Set(result.map(\.id)), ["gpt-6-luna", "gpt-transcribe"])
    }

    func testAnthropicPaginationUsesFixedHostAndFindsSupportedModelOnLaterPage() async throws {
        let result = try await ProviderModelDiscovery.available(provider: .anthropic, apiKey: "fixture") { request in
            XCTAssertEqual(request.url?.host, "api.anthropic.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if request.url?.query?.contains("after_id=") == true {
                return Self.reply(request, #"{"data":[{"id":"claude-sonnet-5-5"}],"has_more":false}"#)
            }
            return Self.reply(request, #"{"data":[{"id":"unsupported"}],"has_more":true,"last_id":"unsupported"}"#)
        }
        XCTAssertEqual(result.map(\.id), ["claude-sonnet-5-5"])
    }

    func testPublicDeepgramListingRequiresNoSecretAndMultilingualMustBeExplicit() async throws {
        let result = try await ProviderModelDiscovery.available(provider: .deepgram, apiKey: nil) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.deepgram.com/v1/models")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return Self.reply(request, #"{"stt":[{"canonical_name":"nova-3-general","batch":true,"multilingual":false},{"canonical_name":"nova-3-general","batch":false,"multilingual":true}],"tts":[{"canonical_name":"fake"}]}"#)
        }
        XCTAssertEqual(result.map(\.id), ["nova-3"])
    }

    func testDeepgramPublicBatchModelSupportsMultilingualFlagWithoutMultiLanguageAlias() async throws {
        let result = try await ProviderModelDiscovery.available(provider: .deepgram, apiKey: nil) { request in
            Self.reply(request, #"{"stt":[{"canonical_name":"nova-3-general","batch":true,"multilingual":true,"languages":["en","ko","ja"]}]}"#)
        }
        XCTAssertEqual(Set(result.map(\.id)), ["nova-3", "nova-3-multilingual"])
    }

    func testRejectedCredentialsReportOnlySanitizedStatus() async throws {
        do {
            _ = try await ProviderModelDiscovery.available(provider: .openAI, apiKey: "fixture") { request in
                Self.reply(request, "sensitive fixture body", status: 401)
            }
            XCTFail("Expected failure")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("sensitive fixture body"))
        }
    }

    func testAnAccountWithOnlySolDoesNotReceiveTheLunaRecommendation() async throws {
        let available = try await ProviderModelDiscovery.available(provider: .openAI, apiKey: "fixture") { request in
            Self.reply(request, #"{"data":[{"id":"gpt-6.2-sol"}]}"#)
        }
        XCTAssertEqual(available.map(\.id), ["gpt-6.2-sol"])
        XCTAssertFalse(available.contains { $0.isRecommendedForProvider })
        XCTAssertEqual(CloudCatalog.preset(id: "gpt-6-luna")?.isRecommendedForProvider, true)
    }
}
