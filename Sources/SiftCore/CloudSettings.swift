import Foundation

public enum CloudProvider: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case openAI = "openai", deepgram, anthropic
    public var id: String { rawValue }
    public var displayName: String {
        switch self { case .openAI: "OpenAI"; case .deepgram: "Deepgram"; case .anthropic: "Anthropic" }
    }
    public var keyURL: URL {
        switch self {
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        case .deepgram: URL(string: "https://console.deepgram.com")!
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")!
        }
    }
}
public enum CloudTaskKind: String, Codable, Hashable, Sendable { case transcription, summary }

public struct CloudPreferences: Codable, Hashable, Sendable {
    public var transcriptionPresetID = "gpt-transcribe"
    public var summaryPresetID = "gpt-6-luna"
    /// A nil cap allows any number of inference attempts in the current UTC month.
    public var monthlyCallLimit: Int?
    private enum LegacyKeys: String, CodingKey { case monthlyBudgetUSD, stopAtBudget }
    public init() {}
    public var isValid: Bool {
        CloudCatalog.preset(id: transcriptionPresetID)?.kind == .transcription &&
        CloudCatalog.preset(id: summaryPresetID)?.kind == .summary &&
        (monthlyCallLimit.map { (0...1_000_000).contains($0) } ?? true)
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transcriptionPresetID = try c.decodeIfPresent(String.self, forKey: .transcriptionPresetID) ?? transcriptionPresetID
        summaryPresetID = try c.decodeIfPresent(String.self, forKey: .summaryPresetID) ?? summaryPresetID
        monthlyCallLimit = try c.decodeIfPresent(Int.self, forKey: .monthlyCallLimit)
        // A previously enforced spending cap cannot safely be converted into calls.
        // Keep uploads off until the user explicitly chooses a new cap.
        let old = try decoder.container(keyedBy: LegacyKeys.self)
        if !c.contains(.monthlyCallLimit), try old.decodeIfPresent(Bool.self, forKey: .stopAtBudget) == true,
           try old.decodeIfPresent(Double.self, forKey: .monthlyBudgetUSD) != nil {
            monthlyCallLimit = 0
        }
    }
}

public struct CloudPreset: Hashable, Identifiable, Sendable {
    public let id: String
    public let modelID: String
    public let displayName: String
    public let provider: CloudProvider
    public let kind: CloudTaskKind
    public let supportsSpeakers: Bool
    public let supportsTimestamps: Bool
    public let supportsReferences: Bool
    public let deprecationDate: String?
    public let minuteRate, inputRate, outputRate: Double
    /// Designated defaults for Sift's supported provider adapters. An absent model
    /// never promotes the next account result, which may have a different price.
    public var isRecommendedForProvider: Bool {
        switch (provider, kind) {
        case (.openAI, .summary): id == "gpt-6-luna"
        case (.anthropic, .summary): id == "claude-sonnet-5-5"
        case (.openAI, .transcription): id == "gpt-transcribe"
        case (.deepgram, .transcription): id == "nova-3"
        default: false
        }
    }
    public var rateDate: String { "2026-12-03" }
    public var pricingURL: URL {
        switch provider {
        case .openAI: URL(string: "https://developers.openai.com/api/docs/pricing")!
        case .deepgram: URL(string: "https://deepgram.com/pricing")!
        case .anthropic: URL(string: "https://platform.claude.com/docs/en/models/overview")!
        }
    }
    public var pricingDescription: String {
        if provider == .deepgram { return "$\(minuteRate)/min · 모델 개선 제외 시 계정 요금이 달라질 수 있습니다." }
        if kind == .transcription { return "$\(minuteRate)/min" }
        return "$\(inputRate) input · $\(outputRate) output / 1M tokens"
    }

    public func estimatedUSD(audioSeconds: Double, inputBytes: Int, outputTokens: Int = 4096) -> Double {
        if kind == .transcription { return max(0, audioSeconds) / 60 * minuteRate }
        // One token per UTF-8 byte plus message framing is a conservative local estimate.
        let input = Double(max(0, inputBytes)) + 256
        return tokenCost(input: input, output: Double(max(0, outputTokens)))
    }

    public func tokenCost(input: Double, output: Double) -> Double {
        let longContext = ["gpt-6-luna", "gpt-6.2-sol"].contains(modelID) && input > 272_000
        return (input * inputRate * (longContext ? 2 : 1) + output * outputRate * (longContext ? 1.5 : 1)) / 1_000_000
    }
}

public enum CloudCatalog {
    private static func audio(_ id: String, _ name: String, _ rate: Double, provider: CloudProvider = .openAI,
                              model: String? = nil, speakers: Bool = false, timed: Bool = false,
                              references: Bool = true, legacy: Bool = false) -> CloudPreset {
        .init(id: id, modelID: model ?? id, displayName: name, provider: provider, kind: .transcription,
              supportsSpeakers: speakers, supportsTimestamps: timed, supportsReferences: references,
              deprecationDate: legacy ? "2027-02-26" : nil, minuteRate: rate, inputRate: 0, outputRate: 0)
    }
    private static func summary(_ id: String, _ name: String, _ provider: CloudProvider, _ input: Double, _ output: Double) -> CloudPreset {
        .init(id: id, modelID: id, displayName: name, provider: provider, kind: .summary,
              supportsSpeakers: false, supportsTimestamps: false, supportsReferences: true, deprecationDate: nil,
              minuteRate: 0, inputRate: input, outputRate: output)
    }
    public static let presets: [CloudPreset] = [
        audio("gpt-transcribe", "GPT Transcribe", 0.0045),
        audio("nova-3", "Nova-3", 0.0043, provider: .deepgram, speakers: true, timed: true, references: false),
        audio("nova-3-multilingual", "Nova-3 Multilingual", 0.0052, provider: .deepgram, model: "nova-3", speakers: true, timed: true, references: false),
        audio("gpt-4o-transcribe-diarize", "GPT-4o Transcribe Diarize", 0.006, speakers: true, timed: true, references: false, legacy: true),
        audio("sift-dual-pass", "Sift Dual Pass", 0.0105, speakers: true, timed: true, legacy: true),
        audio("gpt-4o-transcribe", "GPT-4o Transcribe", 0.006, legacy: true),
        audio("gpt-4o-mini-transcribe", "GPT-4o Mini Transcribe", 0.003, legacy: true),
        audio("whisper-1", "Whisper 1", 0.006, timed: true, legacy: true),
        summary("gpt-6-luna", "GPT-6 Luna", .openAI, 0.10, 0.50),
        summary("gpt-6.2-sol", "GPT-6.2 Sol", .openAI, 2, 10),
        summary("claude-sonnet-5-5", "Claude Sonnet 5.5", .anthropic, 2, 10)
    ]
    public static func preset(id: String) -> CloudPreset? { presets.first { $0.id == id } }
    public static func presets(for kind: CloudTaskKind) -> [CloudPreset] { presets.filter { $0.kind == kind } }
}
