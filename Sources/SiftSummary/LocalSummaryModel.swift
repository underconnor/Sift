import Foundation

public enum LocalSummaryModel: String, CaseIterable, Sendable {
    case compact, balanced

    public static var recommended: Self {
        ProcessInfo.processInfo.physicalMemory >= 24 * 1_073_741_824 ? .balanced : .compact
    }

    public var displayName: String { self == .balanced ? "Qwen3 8B" : "Qwen3 4B" }
    public var downloadBytes: Int64 { self == .balanced ? 5_027_783_488 : 2_497_280_256 }
    var filename: String { "Qwen3-\(self == .balanced ? "8" : "4")B-Q4_K_M.gguf" }

    var checksum: String {
        switch self {
        case .compact: return "7485fe6f11af29433bc51cab58009521f205840f5b4ae3a32fa7f92e8534fdf5"
        case .balanced: return "d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785"
        }
    }

    private var repository: String { self == .balanced ? "Qwen/Qwen3-8B-GGUF" : "Qwen/Qwen3-4B-GGUF" }
    private var revision: String {
        self == .balanced ? "7c41481f57cb95916b40956ab2f0b139b296d974" : "bc640142c66e1fdd12af0bd68f40445458f3869b"
    }

    public var provenanceID: String { "\(repository)@\(revision)/\(filename)#sha256=\(checksum)" }

    var downloadURL: URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(filename)")!
    }
}

public struct LocalSummaryResult: Decodable, Equatable, Sendable {
    public let title: String
    public let summary: String
    public let condensedFromSections: Bool

    public init(title: String, summary: String, condensedFromSections: Bool = false) {
        self.title = title
        self.summary = summary
        self.condensedFromSections = condensedFromSections
    }

    private enum CodingKeys: String, CodingKey { case title, summary, condensedFromSections }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        title = try data.decode(String.self, forKey: .title)
        summary = try data.decode(String.self, forKey: .summary)
        condensedFromSections = try data.decodeIfPresent(Bool.self, forKey: .condensedFromSections) ?? false
    }
}

public enum LocalSummaryError: LocalizedError {
    case emptyTranscript, transcriptTooLong, modelMissing, checksum, runtimeMissing, invalidOutput
    case download(Int), inference(Int32), diskSpace(required: Int64, available: Int64)

    public var errorDescription: String? {
        switch self {
        case .emptyTranscript: return "요약할 전사가 없습니다."
        case .transcriptTooLong: return "전사가 한 번에 처리할 수 있는 범위를 넘었습니다. 구간을 나눠 주세요."
        case .modelMissing: return "선택한 요약 모델을 먼저 설치해 주세요."
        case .checksum: return "다운로드한 모델의 크기 또는 SHA-256 검증에 실패했습니다. 모델을 다시 설치해 주세요."
        case .runtimeMissing: return "앱에 로컬 요약 실행 파일이 없습니다. Sift 앱을 다시 설치해 주세요."
        case .invalidOutput: return "로컬 모델이 완성된 제목과 요약을 반환하지 않았습니다. 다시 시도해 주세요."
        case .download(let status): return "요약 모델을 내려받지 못했습니다 (HTTP \(status))."
        case .inference(let status): return "로컬 요약 실행이 중단되었습니다 (종료 코드 \(status)). 메모리와 모델 설치 상태를 확인해 주세요."
        case .diskSpace(let required, let available):
            let need = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            let free = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
            return "요약 모델을 설치할 저장 공간이 부족합니다. 필요 공간 \(need), 사용 가능 공간 \(free)."
        }
    }
}
