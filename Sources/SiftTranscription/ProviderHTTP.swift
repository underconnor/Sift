import Foundation
import SiftCore

/// Keep provider-supplied fields, which can echo transcript or credential data, out of saved errors.
enum SummaryRequestError: String, LocalizedError {
    case inputLength = "서비스의 입력 길이 한도를 초과했습니다. 참고 자료를 제외하거나 전사를 줄여 주세요 (HTTP 400)."
    case outputFormat = "서비스가 요약 출력 형식을 거절했습니다. 설정에서 다른 요약 모델을 선택해 주세요 (HTTP 400)."
    case model = "서비스가 선택한 요약 모델을 거절했습니다. 설정에서 모델 목록을 새로고침해 주세요 (HTTP 400)."
    case unspecified = "서비스가 요약 요청을 거절했습니다. 지원 문의 시 선택한 모델 이름과 HTTP 400을 알려 주세요."

    var errorDescription: String? { rawValue }

    init(provider: CloudProvider, data: Data) {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let error = json["error"] as? [String: Any] else { self = .unspecified; return }
        switch provider {
        case .openAI:
            let code = error["code"] as? String
            let parameter = error["param"] as? String
            if code == "context_length_exceeded" { self = .inputLength }
            else if code == "model_not_found" || parameter == "model" { self = .model }
            else if code == "invalid_json_schema" || parameter == "text.format" || parameter?.hasPrefix("text.format.") == true {
                self = .outputFormat
            } else { self = .unspecified }
        case .anthropic:
            let tooLong = (error["message"] as? String)?.hasPrefix("prompt is too long") == true
            self = error["type"] as? String == "invalid_request_error" && tooLong ? .inputLength : .unspecified
        case .deepgram: self = .unspecified
        }
    }
}

enum ProviderError: LocalizedError {
    case key, model, language, invalidResponse, audio, empty, tooLong, refused, incomplete
    case partial(String)
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .key: return "유효한 API 키를 입력해 주세요."
        case .model: return "지원하지 않는 전사 모델입니다."
        case .language: return "언어는 자동 감지 또는 두 글자 언어 코드로 지정해 주세요."
        case .invalidResponse: return "서비스 응답에서 예상한 텍스트 또는 시간 정보를 읽을 수 없습니다."
        case .audio: return "하나의 오디오 트랙이 있는 파일을 디코딩할 수 없습니다."
        case .empty: return "사용할 수 있는 전사 텍스트가 없습니다."
        case .tooLong: return "요약할 전사가 요청 크기 한도를 초과했습니다."
        case .refused: return "서비스가 요약 요청을 거절했습니다."
        case .incomplete: return "서비스가 요약을 끝내기 전에 응답이 종료되었습니다."
        case .partial(let detail): return detail
        case .http(let code):
            switch code {
            case 401, 403: return "서비스 인증 또는 모델 접근 권한을 확인해 주세요 (HTTP \(code))."
            case 404: return "서비스 모델이나 엔드포인트를 사용할 수 없습니다 (HTTP 404)."
            case 429: return "서비스 요청 한도 또는 결제 한도에 도달했습니다 (HTTP 429)."
            default: return "서비스 요청이 실패했습니다 (HTTP \(code))."
            }
        }
    }
}

/// Never forward a recording or its authorization header to a redirect destination.
private final class FixedEndpointDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum ProviderHTTP {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 240
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration, delegate: FixedEndpointDelegate(), delegateQueue: nil)
    }()

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        let success = (200..<300).contains(http.statusCode)
        let limit = success ? 4_000_000 : 16_384
        guard response.expectedContentLength <= limit else {
            bytes.task.cancel()
            if !success { return (Data(), http) }
            throw ProviderError.invalidResponse
        }
        var result = Data()
        for try await byte in bytes {
            guard result.count < limit else {
                bytes.task.cancel()
                if !success { return (Data(), http) }
                throw ProviderError.invalidResponse
            }
            result.append(byte)
        }
        return (result, http)
    }

    static func retryDelay(response: HTTPURLResponse, data: Data, failedAttempt: Int) -> TimeInterval? {
        guard failedAttempt < 3, [429, 503].contains(response.statusCode) else { return nil }
        if response.statusCode == 429 {
            guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let error = message["error"] as? [String: Any],
                  error["code"] as? String == "rate_limit_exceeded" else { return nil }
        }
        var delay = Double(failedAttempt)
        if let raw = response.value(forHTTPHeaderField: "Retry-After") {
            let header = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !header.isEmpty, header.utf8.allSatisfy({ (48...57).contains($0) }), let seconds = Double(header) {
                delay = seconds
            } else {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                guard let date = formatter.date(from: header), formatter.string(from: date) == header else { return nil }
                delay = max(0, date.timeIntervalSinceNow)
            }
        }
        guard delay.isFinite, delay <= 10 else { return nil }
        return delay
    }

    static func key(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4096,
              value.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ProviderError.key }
        return value
    }

    static func request(path: String, key: String) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/" + path)!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + (try Self.key(key)), forHTTPHeaderField: "Authorization")
        return request
    }
}
