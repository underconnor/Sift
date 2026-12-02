import Foundation
import SiftCore
import XCTest
@testable import SiftLocal

final class LocalCaptionTests: XCTestCase {
    private actor InputSizes {
        var values: [Int] = []
        func record(_ n: Int) { values.append(n) }
    }

    func testInterimPrecedesStopAndShortTailRetainsSessionOffset() async throws {
        let session = LocalCaptionSession { samples in
            [.init(start: 0, end: Double(samples.count) / 16_000, text: "안녕하세요")]
        }
        let mid = try await session.append(samples: [Float](repeating: 0.05, count: 32_000), startTime: 10)
        XCTAssertEqual(mid?.provisional.first?.text, "안녕하세요")
        XCTAssertEqual(mid?.provisional.first?.start, 10)
        XCTAssertEqual(mid?.provisional.first?.isFinal, false)
        XCTAssertEqual(mid?.confirmedThrough, 10)
        _ = try await session.append(samples: [Float](repeating: 0.05, count: 1_600), startTime: 12)
        let end = try await session.finish()
        XCTAssertEqual(end.confirmed.first?.end ?? 0, 12.1, accuracy: 0.001)
        XCTAssertEqual(end.confirmed.first?.isFinal, true)
        XCTAssertEqual(end.confirmedThrough ?? -1, 12.1, accuracy: 0.00001)
        XCTAssertTrue(end.provisional.isEmpty)
        let again = try await session.finish()
        XCTAssertTrue(again.confirmed.isEmpty)
        XCTAssertEqual(again.confirmedThrough, end.confirmedThrough)
    }

    func testRollingBoundAndRealGapPreserveOffsets() async throws {
        let sizes = InputSizes()
        let session = LocalCaptionSession { samples in
            await sizes.record(samples.count)
            return [.init(start: 0, end: Double(samples.count) / 16_000, text: "spoken")]
        }
        var committed: [TranscriptSegment] = []
        // The same behavioral assertions can be run against two accelerated hours.
        let ticks = ProcessInfo.processInfo.environment["SIFT_LOCAL_EXTENDED_SOAK"] == "1" ? 14_400 : 150
        for tick in 0..<ticks {
            let update = try await session.append(samples: [Float](repeating: 0.05, count: 8_000), startTime: Double(tick) / 2)
            committed += update?.confirmed ?? []
        }
        let nextStart = Double(ticks) / 2 + 10
        let next = try await session.append(samples: [Float](repeating: 0.05, count: 4_000), startTime: nextStart)
        committed += next?.confirmed ?? []
        let end = try await session.finish()
        committed += end.confirmed
        XCTAssertEqual(committed.last?.start ?? -1, nextStart, accuracy: 0.001)
        XCTAssertEqual(committed.last?.end ?? -1, nextStart + 0.25, accuracy: 0.001)
        XCTAssertTrue(zip(committed, committed.dropFirst()).allSatisfy { $0.end <= $1.start + 0.0001 })
        let largest = await sizes.values.max()
        XCTAssertLessThanOrEqual(try XCTUnwrap(largest), 16_000 * 16)
    }

    func testAgreementConfirmsPrefixOnceAndRetainsStableIdentity() async throws {
        let session = LocalCaptionSession { samples in
            let duration = Double(samples.count) / 16_000
            if samples.first == 0.1 {
                return [.init(start: 0, end: 1, text: "first"), .init(start: 1, end: duration, text: "second")]
            }
            return [.init(start: 0, end: duration, text: "second")]
        }
        let a = try await session.append(samples: [Float](repeating: 0.1, count: 16_000) + [Float](repeating: 0.2, count: 16_000), startTime: 0)
        let b = try await session.append(samples: [Float](repeating: 0.2, count: 32_000), startTime: 2)
        XCTAssertEqual(b?.confirmed.map(\.text), ["first"])
        XCTAssertEqual(b?.confirmed.first?.id, a?.provisional.first?.id)
        let c = try await session.finish()
        XCTAssertEqual(c.confirmed.map(\.text), ["second"])
        XCTAssertEqual(c.confirmed.first?.start, 1)
    }

    func testSilenceBypassesModelAndProducesNoSpeech() async throws {
        let session = LocalCaptionSession { _ in XCTFail("Silent PCM should bypass inference"); return [] }
        _ = try await session.append(samples: [Float](repeating: 0, count: 64_000), startTime: 0)
        let end = try await session.finish()
        XCTAssertTrue(end.confirmed.isEmpty)
        XCTAssertTrue(end.provisional.isEmpty)
    }

    func testSilentTrackAdvancesConfirmedTimeWithoutText() async throws {
        let session = LocalCaptionSession { _ in XCTFail("Digital silence should bypass decoding"); return [] }
        for second in [7.0, 9.0, 11.0] {
            let update = try await session.append(samples: [Float](repeating: 0, count: 32_000), startTime: second)
            XCTAssertEqual(update?.confirmedThrough, second + 2)
            XCTAssertTrue(try XCTUnwrap(update).confirmed.isEmpty)
            XCTAssertTrue(try XCTUnwrap(update).provisional.isEmpty)
        }
        _ = try await session.append(samples: [Float](repeating: 0, count: 4000), startTime: 13)
        let end = try await session.finish()
        XCTAssertEqual(end.confirmedThrough, 13.25)
        XCTAssertTrue(end.confirmed.isEmpty && end.provisional.isEmpty)
        XCTAssertNil(LocalCaptionUpdate(confirmed: [], provisional: []).confirmedThrough)
    }

    func testEmptyHypothesisForAudibleInputKeepsTailForAnotherPass() async throws {
        let session = LocalCaptionSession { _ in [] }
        let update = try await session.append(samples: [Float](repeating: 0.01, count: 32_000), startTime: 40)
        XCTAssertEqual(update?.confirmedThrough, 40)
        XCTAssertTrue(try XCTUnwrap(update).confirmed.isEmpty)
        let end = try await session.finish()
        XCTAssertEqual(end.confirmedThrough, 42)
    }
    func testMissingModelAndUnknownIDNeverPrepareOrDownloadImplicitly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = LocalTranscriptionEngine(modelsDirectory: root)
        let installed = await engine.isInstalled(modelID: "openai_whisper-base")
        XCTAssertFalse(installed)
        for id in ["openai_whisper-base", "../unknown"] {
            do { try await engine.prepare(modelID: id); XCTFail("Missing model prepared") } catch {}
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
