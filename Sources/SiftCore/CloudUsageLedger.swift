import Foundation

public enum CloudUsageStatus: String, Codable, Sendable { case reserved, reported, estimated, uncertain }

public struct CloudUsageEntry: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let recordingID: UUID
    public let createdAt: Date
    public let provider: CloudProvider
    public let presetID, modelID, rateDate: String
    public fileprivate(set) var status: CloudUsageStatus
    fileprivate var nanoUSD: Int64
    public var estimatedUSD: Double { Double(nanoUSD) / 1_000_000_000 }
    public fileprivate(set) var audioSeconds: Double?
    public fileprivate(set) var inputTokens, outputTokens: Int?
}
public struct CloudUsageSnapshot: Sendable {
    public let entries: [CloudUsageEntry]
    public var estimatedUSD: Double { entries.reduce(0) { $0 + $1.estimatedUSD } }
    public var uncertainUSD: Double { entries.filter { $0.status == .uncertain || $0.status == .reserved }.reduce(0) { $0 + $1.estimatedUSD } }
}
public enum CloudUsageError: Error, LocalizedError {
    case budgetExceeded, invalidAmount, invalidLedger
    public var errorDescription: String? {
        switch self {
        case .budgetExceeded: "이번 달 Sift 예상 사용액이 예산을 초과하여 요청을 보내지 않았습니다."
        case .invalidAmount: "예상 비용 또는 월 예산을 확인해 주세요."
        case .invalidLedger: "사용 내역을 확인할 수 없어 비용이 발생하는 요청을 중지했습니다."
        }
    }
}

/// Each HTTP attempt is reserved durably before it can leave this Mac.
/// Directory locking spans processes and isolates this ledger from recording metadata.
public struct CloudUsageLedger: Sendable {
    private let rootURL: URL
    private static let fileLimit = 32 * 1024 * 1024
    public init(rootURL: URL) { self.rootURL = rootURL }
    private func directory() throws -> LibraryDirectory {
        try LibraryDirectory.openRoot(rootURL, create: true).child("CloudUsage", create: true)
    }
    private static func file(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return String(format: "%04d-%02d.json", calendar.component(.year, from: date), calendar.component(.month, from: date))
    }
    private static func read(_ directory: LibraryDirectory, file: String) throws -> [CloudUsageEntry] {
        guard try directory.info(file) != nil else { return [] }
        let entries = try JSONDecoder().decode([CloudUsageEntry].self, from: directory.read(file, maximum: fileLimit))
        guard entries.allSatisfy({ $0.nanoUSD >= 0 }) else { throw CloudUsageError.invalidLedger }
        return entries
    }
    private static func save(_ entries: [CloudUsageEntry], in directory: LibraryDirectory, file: String) throws {
        let data = try JSONEncoder().encode(entries)
        guard data.count <= fileLimit else { throw LibraryError.fileTooLarge }
        try directory.replace(file, with: data)
    }
    private static func amount(_ value: Double, round: FloatingPointRoundingRule = .up) throws -> Int64 {
        guard value.isFinite, value >= 0, value <= 1_000_000_000 else { throw CloudUsageError.invalidAmount }
        return Int64((value * 1_000_000_000).rounded(round))
    }

    public func snapshot(at date: Date = Date()) throws -> CloudUsageSnapshot {
        let dir = try directory()
        return try dir.withLock(exclusive: false) {
            CloudUsageSnapshot(entries: try Self.read(dir, file: Self.file(for: date)).sorted { $0.createdAt > $1.createdAt })
        }
    }

    public func reserve(recordingID: UUID, preset: CloudPreset, modelID: String, estimatedUSD: Double,
                        budgetUSD: Double?, audioSeconds: Double? = nil, at date: Date = Date()) throws -> UUID {
        let cost = try Self.amount(estimatedUSD)
        let limit = try budgetUSD.map { try Self.amount($0, round: .down) }
        let dir = try directory(), file = Self.file(for: date)
        return try dir.withLock(exclusive: true) {
            var entries = try Self.read(dir, file: file)
            if let limit {
                var remaining = limit
                for entry in entries {
                    guard entry.nanoUSD <= remaining else { throw CloudUsageError.budgetExceeded }
                    remaining -= entry.nanoUSD
                }
                guard cost <= remaining else { throw CloudUsageError.budgetExceeded }
            }
            let id = UUID()
            entries.append(.init(id: id, recordingID: recordingID, createdAt: date, provider: preset.provider,
                                 presetID: preset.id, modelID: modelID, rateDate: preset.rateDate, status: .reserved,
                                 nanoUSD: cost, audioSeconds: audioSeconds))
            try Self.save(entries, in: dir, file: file)
            return id
        }
    }

    public func settle(id: UUID, status: CloudUsageStatus, estimatedUSD: Double? = nil, audioSeconds: Double? = nil,
                       inputTokens: Int? = nil, outputTokens: Int? = nil, reservedAt date: Date = Date()) throws {
        guard status != .reserved else { throw CloudUsageError.invalidLedger }
        let dir = try directory(), file = Self.file(for: date)
        try dir.withLock(exclusive: true) {
            var entries = try Self.read(dir, file: file)
            guard let i = entries.firstIndex(where: { $0.id == id }) else { throw CloudUsageError.invalidLedger }
            guard entries[i].status == .reserved else { return }
            entries[i].status = status
            if let estimatedUSD { entries[i].nanoUSD = try Self.amount(estimatedUSD) }
            if let audioSeconds { entries[i].audioSeconds = audioSeconds }
            entries[i].inputTokens = inputTokens
            entries[i].outputTokens = outputTokens
            try Self.save(entries, in: dir, file: file)
        }
    }
}
