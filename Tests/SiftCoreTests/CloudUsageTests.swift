import Foundation
import XCTest
@testable import SiftCore

final class CloudUsageTests: XCTestCase {
    func testConcurrentReservationsAndIndeterminateDeliverySurviveReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = CloudUsageLedger(rootURL: root)
        let preset = try XCTUnwrap(CloudCatalog.preset(id: "gpt-transcribe"))
        let ids = await withTaskGroup(of: UUID?.self, returning: [UUID].self) { group in
            for _ in 0..<12 {
                group.addTask {
                    try? ledger.reserve(recordingID: UUID(), preset: preset, modelID: preset.modelID, estimatedUSD: 0.003, callLimit: 2, audioSeconds: 40)
                }
            }
            var ids: [UUID] = []
            for await id in group { if let id { ids.append(id) } }
            return ids
        }
        XCTAssertEqual(ids.count, 2)
        try ledger.settle(id: ids[0], status: .uncertain)
        try ledger.settle(id: ids[1], status: .reported, estimatedUSD: 0.002, audioSeconds: 27)
        let snapshot = try CloudUsageLedger(rootURL: root).snapshot()
        XCTAssertEqual(snapshot.estimatedUSD, 0.005, accuracy: 0.00000001)
        XCTAssertEqual(snapshot.uncertainUSD, 0.003, accuracy: 0.00000001)
        XCTAssertEqual(snapshot.entries.first(where: { $0.id == ids[1] })?.audioSeconds, 27)
    }

    func testLegacyBlockingBudgetMigratesToBlockedAndCanBeExplicitlyCleared() throws {
        let decoder = JSONDecoder()
        var limited = try decoder.decode(CloudPreferences.self, from: Data(#"{"stopAtBudget":true,"monthlyBudgetUSD":25}"#.utf8))
        XCTAssertEqual(limited.monthlyCallLimit, 0)
        limited.monthlyCallLimit = nil
        XCTAssertNil(try decoder.decode(CloudPreferences.self, from: JSONEncoder().encode(limited)).monthlyCallLimit)
        let warnings = try decoder.decode(CloudPreferences.self, from: Data(#"{"stopAtBudget":false,"monthlyBudgetUSD":25}"#.utf8))
        XCTAssertNil(warnings.monthlyCallLimit)
    }

    func testPresetCapabilitiesAndQuotedRates() throws {
        let multilingual = try XCTUnwrap(CloudCatalog.preset(id: "nova-3-multilingual"))
        XCTAssertTrue(multilingual.supportsSpeakers)
        XCTAssertFalse(multilingual.supportsReferences)
        XCTAssertEqual(multilingual.estimatedUSD(audioSeconds: 3600, inputBytes: 0), 0.312, accuracy: 0.00000001)
        let dual = try XCTUnwrap(CloudCatalog.preset(id: "sift-dual-pass"))
        XCTAssertNotNil(dual.deprecationDate)
        XCTAssertEqual(dual.estimatedUSD(audioSeconds: 60, inputBytes: 0), 0.0105, accuracy: 0.00000001)
        XCTAssertTrue(CloudCatalog.presets(for: .summary).contains { $0.provider == .anthropic })
        let defaults = try JSONDecoder().decode(CloudPreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(defaults, CloudPreferences())
    }
    func testReservationMonthSurvivesRolloverAndCannotBeSettledTwice() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = CloudUsageLedger(rootURL: root)
        let before = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-31T23:59:59Z"))
        let after = before.addingTimeInterval(2)
        let preset = try XCTUnwrap(CloudCatalog.preset(id: "gpt-transcribe"))
        let id = try ledger.reserve(recordingID: UUID(), preset: preset, modelID: preset.modelID, estimatedUSD: 0.01, callLimit: 1, at: before)
        XCTAssertEqual(try ledger.snapshot(at: before).uncertainUSD, 0.01, accuracy: 0.000001)
        XCTAssertTrue(try ledger.snapshot(at: after).entries.isEmpty)
        try ledger.settle(id: id, status: .reported, estimatedUSD: 0.009, reservedAt: before)
        try ledger.settle(id: id, status: .uncertain, estimatedUSD: 0.02, reservedAt: before)
        XCTAssertEqual(try ledger.snapshot(at: before).estimatedUSD, 0.009, accuracy: 0.000001)
    }

    func testInvalidRatesAndCallLimitsAreRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = CloudUsageLedger(rootURL: root)
        let preset = try XCTUnwrap(CloudCatalog.preset(id: "gpt-transcribe"))
        for invalid in [-1.0, Double.nan, Double.infinity] {
            XCTAssertThrowsError(try ledger.reserve(recordingID: UUID(), preset: preset, modelID: preset.modelID, estimatedUSD: invalid, callLimit: nil))
        }
        for invalid in [-1, 1_000_001] {
            var preferences = CloudPreferences()
            preferences.monthlyCallLimit = invalid
            XCTAssertFalse(preferences.isValid)
        }
        XCTAssertTrue(try ledger.snapshot().entries.isEmpty)
    }

}
