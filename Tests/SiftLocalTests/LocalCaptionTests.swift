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

    private func sessionWithReviewedWordEnding(
        earlyReply: Bool = false,
        afterCut: @escaping ([Float], [Range<Int>]) -> [Range<Int>] = { _, regions in regions }
    ) async throws -> LocalCaptionSession {
        // 1 marks the question, 2 its final phoneme, 3 the reply, and 4 a later utterance.
        let session = LocalCaptionSession(speechRegions: { samples in
            var regions: [Range<Int>] = []
            if samples.first == 1 { regions.append(0..<20_000) }
            if samples.first == 2 { regions.append(0..<4_000) }
            for marker: Float in [3, 4] {
                if let start = samples.firstIndex(of: marker), let end = samples.lastIndex(of: marker) {
                    regions.append(start..<(end + 1))
                }
            }
            return samples.first == 1 ? regions : afterCut(samples, regions)
        }) { samples in
            switch samples.first {
            case 1: return [.init(start: 0, end: 1, text: "Ready?")]
            case 2: return [.init(start: 0, end: 0.25, text: "orphan")]
            case 3: return [.init(start: 0, end: 0.25, text: "네")]
            case 4: return [.init(start: 0, end: 0.25, text: "Later")]
            default: XCTFail("Unexpected synthetic speech region"); return []
            }
        }
        let first = [Float](repeating: 1, count: 16_000) + [Float](repeating: 2, count: 4_000)
        _ = try await session.append(samples: first + [Float](repeating: 0, count: 12_000), startTime: 0)
        let second = [Float](repeating: earlyReply ? 3 : 0, count: 4_000) + [Float](repeating: 0, count: 28_000)
        let agreed = try await session.append(samples: second, startTime: 2)
        XCTAssertEqual(agreed?.confirmed.map(\.text), ["Ready?"])
        XCTAssertEqual(agreed?.provisional.map(\.text), earlyReply ? ["네"] : [])
        XCTAssertEqual(agreed?.confirmedThrough, 1)
        return session
    }

    func testFinishingAfterAStableCommitSkipsOnlyTheReviewedWordEnding() async throws {
        let session = try await sessionWithReviewedWordEnding()
        _ = try await session.append(samples: [Float](repeating: 3, count: 4_000), startTime: 4)
        let end = try await session.finish()
        XCTAssertEqual(end.confirmed.map(\.text), ["네"])
        XCTAssertEqual(end.confirmed.first?.start ?? -1, 4, accuracy: 0.001)
        XCTAssertEqual(end.confirmed.first?.end ?? -1, 4.25, accuracy: 0.001)
    }

    func testReviewedWordEndingStaysSuppressedWhileNewReplyAwaitsAgreement() async throws {
        let session = try await sessionWithReviewedWordEnding()
        let reply = [Float](repeating: 3, count: 4_000) + [Float](repeating: 0, count: 28_000)
        let first = try await session.append(samples: reply, startTime: 4)
        XCTAssertEqual(first?.provisional.map(\.text), ["네"])
        XCTAssertEqual(first?.confirmedThrough, 1)
        let second = try await session.append(samples: [Float](repeating: 0, count: 32_000), startTime: 6)
        XCTAssertEqual(second?.confirmed.map(\.text), ["네"])
        XCTAssertEqual(second?.confirmed.first?.id, first?.provisional.first?.id)
        XCTAssertEqual(second?.confirmedThrough, 4.25)
        XCTAssertTrue(try XCTUnwrap(second).provisional.isEmpty)
    }

    func testReplyThatPrecedesQuestionCommitSurvivesARecenteredClassifier() async throws {
        let session = try await sessionWithReviewedWordEnding(earlyReply: true) { samples, regions in
            samples.count == 80_000 ? [] : regions
        }
        let silence = [Float](repeating: 0, count: 32_000)
        let missed = try await session.append(samples: silence, startTime: 4)
        XCTAssertEqual(missed?.provisional.map(\.text), ["네"])
        XCTAssertEqual(missed?.provisional.first?.isFinal, false)
        XCTAssertTrue(try XCTUnwrap(missed).confirmed.isEmpty)
        XCTAssertEqual(missed?.confirmedThrough, 1)
        let recovered = try await session.append(samples: silence, startTime: 6)
        XCTAssertEqual(recovered?.confirmed.map(\.text), ["네"])
        XCTAssertEqual(recovered?.confirmed.first?.id, missed?.provisional.first?.id)
        XCTAssertEqual(recovered?.confirmedThrough, 2.25)
        XCTAssertTrue(try XCTUnwrap(recovered).provisional.isEmpty)
    }

    func testPartialCommitSuppressesOldPhonemeAndRechecksPendingReply() async throws {
        let session = try await sessionWithReviewedWordEnding(earlyReply: true)
        let update = try await session.append(samples: [Float](repeating: 0, count: 32_000), startTime: 4)
        XCTAssertEqual(update?.confirmed.map(\.text), ["네"])
        XCTAssertEqual(update?.confirmedThrough, 2.25)
        XCTAssertTrue(try XCTUnwrap(update).provisional.isEmpty)
    }

    func testLaterDetectedUtteranceDoesNotEraseAnUncoveredReply() async throws {
        let session = try await sessionWithReviewedWordEnding(earlyReply: true) { samples, regions in
            samples.count == 80_000 ? regions.filter { samples[$0.lowerBound] != 3 } : regions
        }
        let later = [Float](repeating: 4, count: 4_000) + [Float](repeating: 0, count: 28_000)
        let partial = try await session.append(samples: later, startTime: 4)
        XCTAssertEqual(partial?.provisional.map(\.text), ["네", "Later"])
        XCTAssertEqual(partial?.confirmedThrough, 1)
        let restored = try await session.append(samples: [Float](repeating: 0, count: 32_000), startTime: 6)
        XCTAssertEqual(restored?.confirmed.map(\.text), ["네", "Later"])
        XCTAssertEqual(restored?.confirmed.map(\.id), partial?.provisional.map(\.id))
    }

    func testGenuineDecoderEmptyResultCanRemoveProvisionalText() async throws {
        let session = LocalCaptionSession { samples in
            samples.count == 32_000 ? [.init(start: 0, end: 1, text: "tentative")] : []
        }
        let chunk = [Float](repeating: 0.2, count: 32_000)
        let first = try await session.append(samples: chunk, startTime: 0)
        XCTAssertEqual(first?.provisional.map(\.text), ["tentative"])
        let second = try await session.append(samples: chunk, startTime: 2)
        XCTAssertTrue(try XCTUnwrap(second).provisional.isEmpty)
        XCTAssertTrue(try XCTUnwrap(second).confirmed.isEmpty)
    }

    func testPartialCoverageReplaysTheEntireProvisionalUtteranceOnce() async throws {
        for detected in [[0..<9_600], [0..<9_600, 26_400..<32_000]] {
            let sizes = InputSizes()
            let session = LocalCaptionSession(speechRegions: { samples in
                samples.count == 32_000 ? [samples.indices] : detected
            }) { samples in
                await sizes.record(samples.count)
                return samples.count >= 28_800 ? [.init(start: 0.5, end: 1.8, text: "complete phrase")] : []
            }
            let utterance = [Float](repeating: 0.1, count: 32_000)
            let first = try await session.append(samples: utterance, startTime: 0)
            let next = try await session.append(samples: [Float](repeating: 0, count: 32_000), startTime: 2)
            XCTAssertEqual(next?.confirmed.map(\.text), ["complete phrase"])
            XCTAssertEqual(next?.confirmed.first?.id, first?.provisional.first?.id)
            let calls = await sizes.values
            XCTAssertEqual(calls.count, 2)
            XCTAssertGreaterThanOrEqual(calls.last ?? 0, 28_800)
        }
    }

    func testOverlappingRowsKeepFullAudioUntilTheReplyAgrees() async throws {
        let session = LocalCaptionSession(speechRegions: { samples in
            samples.first == 1 ? [samples.indices] : [0..<4_000]
        }) { samples in
            guard samples.first == 1 else { return [] }
            var rows = [TranscriptSegment(start: 0, end: 1, text: "question")]
            if samples.count >= 64_000 {
                rows.append(.init(start: 0.85, end: 1.25, text: samples.count == 64_000 ? "tentative" : "reply"))
            }
            return rows
        }
        let first = [Float](repeating: 1, count: 16_000) + [Float](repeating: 2, count: 16_000)
        let silence = [Float](repeating: 0, count: 32_000)
        _ = try await session.append(samples: first, startTime: 0)
        let partial = try await session.append(samples: silence, startTime: 2)
        XCTAssertEqual(partial?.provisional.map(\.text), ["question", "tentative"])
        XCTAssertEqual(partial?.confirmedThrough, 0)
        let revised = try await session.append(samples: silence, startTime: 4)
        XCTAssertEqual(revised?.provisional.map(\.text), ["question", "reply"])
        XCTAssertEqual(revised?.confirmedThrough, 0)
        let agreed = try await session.append(samples: silence, startTime: 6)
        XCTAssertEqual(agreed?.confirmed.map(\.text), ["question", "reply"])
        XCTAssertEqual(agreed?.confirmedThrough, 1.25)
    }

    func testCapacityCommitsTheEntireOverlappingGroupOnceAtItsLatestEnd() async throws {
        let sizes = InputSizes()
        let session = LocalCaptionSession { samples in
            await sizes.record(samples.count)
            let duration = Double(samples.count) / 16_000
            return [.init(start: 0, end: 1, text: "question"),
                    .init(start: 0.85, end: duration, text: "long reply \(samples.count)"),
                    .init(start: 1, end: duration - 0.25, text: "nested reply \(samples.count)")]
        }
        let chunk = [Float](repeating: 0.1, count: 32_000)
        for i in 0..<8 {
            let update = try await session.append(samples: chunk, startTime: Double(i * 2))
            if i < 7 {
                XCTAssertTrue(try XCTUnwrap(update).confirmed.isEmpty)
                XCTAssertEqual(update?.confirmedThrough, 0)
            } else {
                XCTAssertEqual(update?.confirmed.map(\.text), ["question", "long reply 256000", "nested reply 256000"])
                XCTAssertEqual(update?.confirmedThrough, 16)
            }
        }
        let final = try await session.finish()
        XCTAssertTrue(final.confirmed.isEmpty)
        let calls = await sizes.values
        XCTAssertEqual(calls.max(), 16 * 16_000)
    }

    func testRecenteredHeadRechecksPreviouslyUnseenAudioBeforeTheCommit() async throws {
        // The first pass hears the question through 1.25 s. A re-centered pass
        // later admits 1–2 s, entirely inside audio present before that commit.
        for replyStart in [18_000, 24_000, -1] {
            let novelCalls = InputSizes()
            let session = LocalCaptionSession(speechRegions: { samples in
                if samples.first == 1 { return [0..<20_000] }
                if samples.first == 2 { return [0..<16_000] }
                await novelCalls.record(samples.count)
                guard let first = samples.firstIndex(of: 3), let last = samples.lastIndex(of: 3) else { return [] }
                return [first..<(last + 1)]
            }) { samples in
                if samples.first == 1 { return [.init(start: 0, end: 1, text: "question")] }
                guard let first = samples.firstIndex(of: 3), let last = samples.lastIndex(of: 3) else {
                    XCTFail("The rejected noise suffix reached the decoder.")
                    return []
                }
                XCTAssertGreaterThanOrEqual(first, 8_000, "Provide analysis context for the brief recovered audio.")
                return [.init(start: Double(first - 100) / 16_000, end: Double(last + 101) / 16_000, text: "네")]
            }
            var input = [Float](repeating: 1, count: 16_000) + [Float](repeating: 2, count: 4_000)
            input += [Float](repeating: 4, count: 12_000)
            if replyStart >= 0 {
                input.replaceSubrange(replyStart..<(replyStart + 4_000), with: repeatElement(3, count: 4_000))
            }
            _ = try await session.append(samples: input, startTime: 0)
            let agreed = try await session.append(samples: [Float](repeating: 0, count: 32_000), startTime: 2)
            XCTAssertEqual(agreed?.confirmed.map(\.text), ["question"])
            _ = try await session.append(samples: [Float](repeating: 0, count: 4_000), startTime: 4)
            let end = try await session.finish()
            let checks = await novelCalls.values
            XCTAssertEqual(checks, [12_000])
            XCTAssertEqual(end.confirmed.map(\.text), replyStart < 0 ? [] : ["네"])
            if let row = end.confirmed.first {
                XCTAssertEqual(row.start, Double(max(20_000, replyStart)) / 16_000, accuracy: 0.0001)
                XCTAssertEqual(row.end, Double(replyStart + 4_000) / 16_000, accuracy: 0.0001)
            }
        }
    }

    private func finishPaddedReply(returning decoded: [TranscriptSegment]) async throws -> [TranscriptSegment] {
        let session = LocalCaptionSession(speechRegions: { samples in
            if samples.first == 1 { return [0..<20_000] }
            if samples.first == 2 { return [0..<8_000] }
            return samples.first == 3 ? [samples.indices] : []
        }) { samples in
            if samples.first == 1 { return [.init(start: 0, end: 1, text: "question")] }
            XCTAssertEqual(samples.count, 20_000) // 0.25 s of reply between two 0.5 s pads.
            return decoded
        }
        let first = [Float](repeating: 1, count: 16_000) + [Float](repeating: 2, count: 4_000)
        _ = try await session.append(samples: first + [Float](repeating: 3, count: 12_000), startTime: 0)
        _ = try await session.append(samples: [Float](repeating: 0, count: 32_000), startTime: 2)
        _ = try await session.append(samples: [Float](repeating: 0, count: 4_000), startTime: 4)
        return try await session.finish().confirmed
    }

    func testSingleRecognizedRowTimedInEitherPadUsesTheActualReplyInterval() async throws {
        for (start, end) in [(0.0, 0.45), (0.8, 1.2)] {
            let rows = try await finishPaddedReply(returning: [.init(start: start, end: end, text: " 네 ")])
            XCTAssertEqual(rows.map(\.text), ["네"])
            XCTAssertEqual(rows.first?.start, 1.25)
            XCTAssertEqual(rows.first?.end, 1.5)
        }
    }

    func testPaddedReplyRejectsMalformedOrAmbiguousRowsAndKeepsGroundedTiming() async throws {
        let leading = TranscriptSegment(start: 0, end: 0.45, text: "padding")
        let trailing = TranscriptSegment(start: 0.8, end: 1.2, text: "padding")
        let invalid: [[TranscriptSegment]] = [
            [], [leading, trailing], [leading, leading], [.init(start: 0.4, end: 0.2, text: "reversed")],
            [.init(start: 0.4, end: 0.4, text: "empty interval")], [.init(start: .nan, end: 0.4, text: "invalid")],
            [.init(start: 0.5, end: .infinity, text: "invalid")], [.init(start: -0.2, end: 0, text: "before")],
            [.init(start: 1.25, end: 1.4, text: "after")], [.init(start: 0, end: 0.3, text: " ")]
        ]
        for decoded in invalid {
            let rows = try await finishPaddedReply(returning: decoded)
            XCTAssertTrue(rows.isEmpty)
        }
        let grounded = TranscriptSegment(start: 0.45, end: 0.6, text: "speech")
        let rows = try await finishPaddedReply(returning: [leading, grounded, trailing])
        XCTAssertEqual(rows.map(\.text), ["speech"])
        XCTAssertEqual(rows.first?.start, 1.25)
        XCTAssertEqual(rows.first?.end ?? 0, 1.35, accuracy: 0.000001)
    }

    func testAContinuouslyMissedHeadAndStableLaterSpeechReachBoundedCommit() async throws {
        let session = try await sessionWithReviewedWordEnding(earlyReply: true) { samples, regions in
            regions.filter { samples[$0.lowerBound] != 3 }
        }
        let later = [Float](repeating: 4, count: 4_000) + [Float](repeating: 0, count: 28_000)
        _ = try await session.append(samples: later, startTime: 4)
        let awaiting = try await session.append(samples: [Float](repeating: 0, count: 32_000), startTime: 6)
        XCTAssertEqual(awaiting?.provisional.map(\.text), ["네", "Later"])
        XCTAssertTrue(try XCTUnwrap(awaiting).confirmed.isEmpty)
        let limit = try await session.append(samples: [Float](repeating: 0, count: 9 * 16_000), startTime: 8)
        XCTAssertEqual(limit?.confirmed.map(\.text), ["네", "Later"])
        XCTAssertEqual(limit?.confirmed.map(\.id), awaiting?.provisional.map(\.id))
        let finished = try await session.finish()
        XCTAssertTrue(finished.confirmed.isEmpty)
    }

    func testClassifierAbstentionPreservesReplyAtFinishGapAndCapacity() async throws {
        for boundary in ["finish", "gap", "capacity"] {
            let session = try await sessionWithReviewedWordEnding(earlyReply: true) { _, _ in [] }
            var emitted: [TranscriptSegment] = []
            _ = try await session.append(samples: [Float](repeating: 0, count: 4_000), startTime: 4)
            if boundary == "gap" {
                let afterGap = try await session.append(samples: [Float](repeating: 0, count: 4_000), startTime: 8)
                emitted += try XCTUnwrap(afterGap).confirmed
            } else if boundary == "capacity" {
                let update = try await session.append(samples: [Float](repeating: 0, count: 16 * 16_000), startTime: 4.25)
                emitted += try XCTUnwrap(update).confirmed
            }
            emitted += try await session.finish().confirmed
            XCTAssertEqual(emitted.map(\.text), ["네"], boundary)
        }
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
