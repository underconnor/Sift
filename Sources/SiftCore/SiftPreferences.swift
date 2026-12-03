import Foundation
import CryptoKit

public enum LocalEngineChoice: String, Codable, CaseIterable, Sendable { case whisperKit }
public enum LocalQuality: String, Codable, CaseIterable, Sendable { case fast, balanced, quality }
public enum SummaryExecution: String, Codable, CaseIterable, Sendable { case onDevice, api }
public enum LocalLanguage: String, Codable, CaseIterable, Sendable {
    case ko, en, auto, mixed, ja, zh, es, fr, de, it, pt, vi, th, id, hi, ar, ru, nl

    public var inferenceCode: String { self == .mixed ? LocalLanguage.auto.rawValue : rawValue }
    public func displayName(in language: InterfaceLanguage) -> String {
        if self == .auto || self == .mixed { return language.text("자동 감지", "Detect automatically") }
        return language.locale.localizedString(forLanguageCode: rawValue) ?? rawValue
    }
}

public enum LocalModelSelection: Codable, Hashable, Sendable {
    case automatic
    case manual(id: String)
}

public enum LocalModelFamily: String, Codable, CaseIterable, Sendable {
    case tiny, base, small, medium, largeV3Turbo, largeV3
}

public struct LocalModelDescriptor: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let family: LocalModelFamily
    public let isMultilingual: Bool
    public let downloadSizeBytes: Int64?

    public init(id: String, displayName: String, family: LocalModelFamily, isMultilingual: Bool = true, downloadSizeBytes: Int64? = nil) {
        self.id = id
        self.displayName = displayName
        self.family = family
        self.isMultilingual = isMultilingual
        self.downloadSizeBytes = downloadSizeBytes
    }

    /// Byte totals include the tokenizer and all files in SiftLocal's pinned LocalAssetIndex.
    public static let catalog: [Self] = [
        .init(id: "openai_whisper-tiny", displayName: "Whisper Tiny", family: .tiny, downloadSizeBytes: 79_400_529),
        .init(id: "openai_whisper-base", displayName: "Whisper Base", family: .base, downloadSizeBytes: 149_484_585),
        .init(id: "openai_whisper-small", displayName: "Whisper Small", family: .small, downloadSizeBytes: 489_252_581),
        .init(id: "openai_whisper-large-v3-v20240930_626MB", displayName: "Whisper Large v3 Turbo", family: .largeV3Turbo, downloadSizeBytes: 629_482_970)
    ]
}

public struct HardwareProfile: Hashable, Sendable {
    public enum Architecture: String, Hashable, Sendable { case appleSilicon, intel, other }
    public let architecture: Architecture
    public let memoryGiB: Int

    public init(architecture: Architecture, memoryGiB: Int) {
        self.architecture = architecture
        self.memoryGiB = max(0, memoryGiB)
    }

    public static var current: Self {
        #if os(macOS) && arch(arm64)
        let architecture = Architecture.appleSilicon
        #elseif os(macOS) && arch(x86_64)
        let architecture = Architecture.intel
        #else
        let architecture = Architecture.other
        #endif
        return Self(architecture: architecture, memoryGiB: Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824))
    }

    /// Product defaults, not measured speed, accuracy, or minimum memory requirements.
    fileprivate func preferredFamily(for quality: LocalQuality) -> LocalModelFamily {
        switch (architecture, quality) {
        case (.appleSilicon, .fast):
            if memoryGiB >= 16 { return .small }
            return memoryGiB >= 8 ? .base : .tiny
        case (.appleSilicon, .balanced):
            if memoryGiB >= 24 { return .largeV3Turbo }
            return memoryGiB >= 8 ? .small : .base
        case (.appleSilicon, .quality):
            if memoryGiB >= 32 { return .largeV3 }
            return memoryGiB >= 16 ? .largeV3Turbo : .small
        case (_, .fast): return .tiny
        case (_, .balanced): return memoryGiB >= 16 ? .small : .base
        case (_, .quality): return memoryGiB >= 16 ? .medium : .small
        }
    }
}

public struct SiftPreferences: Hashable, Codable, Sendable {
    public var engine: LocalEngineChoice = .whisperKit
    public var modelSelection: LocalModelSelection = .automatic
    public var quality: LocalQuality = .balanced
    public var language: LocalLanguage = .ko
    public var captureSource: AudioSource = .microphone
    public var autoSummary = false
    public var summaryAfterStop = true
    public var autoTitle = true
    public var summaryModelID = "automatic"
    public var summaryExecution: SummaryExecution = .onDevice
    public var diarizationEnabled = true
    public var interfaceLanguage: InterfaceLanguage = .ko
    public var cloud = CloudPreferences()
    public var mcpEnabled = false
    public var mcpAllowAudio = false

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        engine = try fields.decodeIfPresent(LocalEngineChoice.self, forKey: .engine) ?? engine
        modelSelection = try fields.decodeIfPresent(LocalModelSelection.self, forKey: .modelSelection) ?? modelSelection
        quality = try fields.decodeIfPresent(LocalQuality.self, forKey: .quality) ?? quality
        language = try fields.decodeIfPresent(LocalLanguage.self, forKey: .language) ?? language
        captureSource = try fields.decodeIfPresent(AudioSource.self, forKey: .captureSource) ?? captureSource
        autoSummary = try fields.decodeIfPresent(Bool.self, forKey: .autoSummary) ?? autoSummary
        summaryAfterStop = try fields.decodeIfPresent(Bool.self, forKey: .summaryAfterStop) ?? summaryAfterStop
        autoTitle = try fields.decodeIfPresent(Bool.self, forKey: .autoTitle) ?? autoTitle
        summaryModelID = try fields.decodeIfPresent(String.self, forKey: .summaryModelID) ?? summaryModelID
        summaryExecution = try fields.decodeIfPresent(SummaryExecution.self, forKey: .summaryExecution) ?? summaryExecution
        diarizationEnabled = try fields.decodeIfPresent(Bool.self, forKey: .diarizationEnabled) ?? diarizationEnabled
        interfaceLanguage = try fields.decodeIfPresent(InterfaceLanguage.self, forKey: .interfaceLanguage) ?? interfaceLanguage
        cloud = try fields.decodeIfPresent(CloudPreferences.self, forKey: .cloud) ?? cloud
        mcpEnabled = try fields.decodeIfPresent(Bool.self, forKey: .mcpEnabled) ?? mcpEnabled
        mcpAllowAudio = try fields.decodeIfPresent(Bool.self, forKey: .mcpAllowAudio) ?? mcpAllowAudio
    }

    public var shouldSummarizeAfterStop: Bool { autoSummary && summaryAfterStop }

    public static var recoveryDefaults: Self {
        var settings = Self()
        settings.cloud.monthlyBudgetUSD = 0
        settings.cloud.stopAtBudget = true
        return settings
    }

    public func recommendedModel(in catalog: [LocalModelDescriptor] = LocalModelDescriptor.catalog,
                                 hardware: HardwareProfile = .current) -> LocalModelDescriptor? {
        let families = LocalModelFamily.allCases
        guard let target = families.firstIndex(of: hardware.preferredFamily(for: quality)) else { return nil }
        for family in families[...target].reversed() {
            if let model = catalog.first(where: { $0.family == family && supportsLanguage($0) }) { return model }
        }
        return nil
    }

    public func selectedModel(in catalog: [LocalModelDescriptor] = LocalModelDescriptor.catalog,
                              hardware: HardwareProfile = .current) -> LocalModelDescriptor? {
        switch modelSelection {
        case .automatic: return recommendedModel(in: catalog, hardware: hardware)
        case let .manual(id): return catalog.first { $0.id == id && supportsLanguage($0) }
        }
    }

    private func supportsLanguage(_ model: LocalModelDescriptor) -> Bool { model.isMultilingual || language == .en }

    fileprivate var isValid: Bool {
        guard cloud.isValid else { return false }
        guard captureSource != .imported, ["automatic", "compact", "balanced"].contains(summaryModelID) else { return false }
        if case let .manual(id) = modelSelection {
            return !id.isEmpty && id.utf8.count <= 255 && id.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 || $0 == 46
            } && id != "." && id != ".."
        }
        return true
    }
}

public enum PreferenceLoadStatus: Equatable, Sendable {
    case missing, saved, malformed, newerVersion, unavailable

    public var isUsable: Bool { self == .missing || self == .saved }
}

public enum PreferenceStorageError: LocalizedError {
    case newerVersion, invalidSettings, malformed, recoveryNotNeeded

    public var errorDescription: String? {
        switch self {
        case .newerVersion: return "A newer Sift version saved these preferences."
        case .invalidSettings: return "These recording preferences contain an invalid value."
        case .malformed: return "The saved settings need recovery."
        case .recoveryNotNeeded: return "The settings have changed. Recheck them before recovery."
        }
    }
}

public struct SiftPreferencesRepository: Sendable {
    public let rootURL: URL
    public var modelsDirectoryURL: URL { rootURL.appendingPathComponent("Models", isDirectory: true) }
    private static let filename = "preferences.json"
    private static let currentVersion = 1
    private struct Header: Decodable { let version: Int }
    private struct FileContents: Codable {
        let version: Int
        let preferences: SiftPreferences
    }

    public init(rootURL: URL? = nil) throws { self.rootURL = try LibraryStore(rootURL: rootURL).rootURL }

    public func load(defaults: SiftPreferences = SiftPreferences()) throws -> SiftPreferences {
        try loadWithStatus(defaults: defaults).preferences
    }

    public func loadWithStatus(defaults: SiftPreferences = SiftPreferences()) throws -> (preferences: SiftPreferences, status: PreferenceLoadStatus) {
        let root: LibraryDirectory
        do { root = try LibraryDirectory.openRoot(rootURL, create: false) }
        catch let error as POSIXError where error.code == .ENOENT { return (defaults, .missing) }
        return try root.withLock(exclusive: false) { try read(root, defaults: defaults) }
    }

    public func save(_ preferences: SiftPreferences) throws {
        guard preferences.isValid else { throw PreferenceStorageError.invalidSettings }
        let data = try JSONEncoder().encode(FileContents(version: Self.currentVersion, preferences: preferences))
        let root = try LibraryDirectory.openRoot(rootURL, create: true)
        try root.withLock(exclusive: true) {
            switch try read(root, defaults: preferences).status {
            case .newerVersion: throw PreferenceStorageError.newerVersion
            case .malformed, .unavailable: throw PreferenceStorageError.malformed
            case .missing, .saved: break
            }
            try root.replace(Self.filename, with: data)
        }
    }

    /// Re-check under the same lock as ordinary saves. A failed or interrupted
    /// replacement leaves either the original in place or a byte-for-byte backup.
    @discardableResult public func recoverMalformed() throws -> URL {
        let root = try LibraryDirectory.openRoot(rootURL, create: false)
        return try root.withLock(exclusive: true) {
            let raw = try root.read(Self.filename, maximum: 64 * 1024)
            let status = try decode(raw, defaults: .recoveryDefaults).status
            guard status != .newerVersion else { throw PreferenceStorageError.newerVersion }
            guard status == .malformed else { throw PreferenceStorageError.recoveryNotNeeded }
            let digest = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
            let backup = "preferences-backup-\(digest).json"
            if try root.info(backup) == nil {
                try root.replace(backup, with: raw)
            } else {
                guard try root.read(backup, maximum: 64 * 1024) == raw else { throw PreferenceStorageError.invalidSettings }
            }
            let reset = try JSONEncoder().encode(FileContents(version: Self.currentVersion, preferences: .recoveryDefaults))
            try root.replace(Self.filename, with: reset)
            return rootURL.appendingPathComponent(backup)
        }
    }

    private func read(_ root: LibraryDirectory, defaults: SiftPreferences) throws -> (preferences: SiftPreferences, status: PreferenceLoadStatus) {
        guard try root.info(Self.filename) != nil else { return (defaults, .missing) }
        let data = try root.read(Self.filename, maximum: 64 * 1024)
        return try decode(data, defaults: defaults)
    }

    private func decode(_ data: Data, defaults: SiftPreferences) throws -> (preferences: SiftPreferences, status: PreferenceLoadStatus) {
        do {
            let decoder = JSONDecoder()
            let header = try decoder.decode(Header.self, from: data)
            if header.version > Self.currentVersion { return (defaults, .newerVersion) }
            guard header.version == Self.currentVersion else { return (defaults, .malformed) }
            let file = try decoder.decode(FileContents.self, from: data)
            guard file.preferences.isValid else { return (defaults, .malformed) }
            return (file.preferences, .saved)
        } catch is DecodingError {
            return (defaults, .malformed)
        }
    }
}
