import Foundation
import SiftCapture
import SiftCore
import SiftLocal
import XCTest
@testable import SiftApp

private struct CaptionFixture: LocalCaptionStreaming {
    let decode: @Sendable (Double) async throws -> LocalCaptionUpdate?
    func append(samples: [Float], startTime: Double) async throws -> LocalCaptionUpdate? {
        try await decode(startTime)
    }
    func finish() async throws -> LocalCaptionUpdate { .init(confirmed: [], provisional: []) }
}

private actor CaptionLatch {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func hold() async {
        guard !open else { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        open = true
        let pending = waiting
        waiting.removeAll()
        for item in pending { item.resume() }
    }
}

private actor CaptionFixtures {
    let sessions: [CaptionFixture]
    private(set) var count = 0
    private(set) var installed = true
    init(_ sessions: [CaptionFixture]) { self.sessions = sessions }
    func setInstalled(_ value: Bool) { installed = value }
    func make() throws -> CaptionFixture {
        guard count < sessions.count else { throw CaptionFixtureError.unexpectedSession }
        defer { count += 1 }
        return sessions[count]
    }
}

private enum CaptionFixtureError: Error { case transient, unexpectedSession }

private func update(_ text: String, start: Double, end: Double) -> LocalCaptionUpdate {
    .init(confirmed: [.init(start: start, end: end, text: text, origin: .live)], provisional: [])
}

private typealias PCMInput = @Sendable (CapturedAudioChunk) -> Void

/// The production handler deliberately blocks its non-main capture queue until consumed.
/// Send from a GCD worker so waits never block the main actor or Swift's cooperative pool.
private func deliver(_ input: @escaping PCMInput, at start: Double, source: AudioSource = .microphone) async {
    await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async {
            input(.init(samples: [0.125, -0.125], start: start, source: source))
            done.resume()
        }
    }
}

@MainActor
final class LocalCaptionControllerTests: XCTestCase {
    private func controller(installed: @escaping @Sendable (String) async -> Bool = { _ in true },
                            prepare: @escaping @Sendable (String) async throws -> Void = { _ in },
                            make: @escaping @Sendable (String, String) async throws -> any LocalCaptionStreaming)
    -> LocalWorkspaceController {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return LocalWorkspaceController(modelsDirectory: directory, speechBackend: .init(installed: installed,
                                                                                       prepare: prepare, makeSession: make))
    }

    func testStopReleasesPCMReaderWhilePreparationIsStillSuspended() async {
        let latch = CaptionLatch()
        let started = expectation(description: "Preparation started")
        let returned = expectation(description: "PCM reader returned before preparation resumed")
        let unexpectedSession = expectation(description: "Stopped recording created a live caption session")
        unexpectedSession.isInverted = true
        let model = controller(prepare: { _ in started.fulfill(); await latch.hold() }) { _, _ in
            unexpectedSession.fulfill()
            return CaptionFixture { _ in nil }
        }
        let input = model.begin(id: UUID(), modelID: "fixture", language: "ko") { _ in XCTFail("Stopped consumer published") }
        let delivering = Task { await deliver(input, at: 0); returned.fulfill() }
        await fulfillment(of: [started], timeout: 3)
        let stopped = model.endLive()
        XCTAssertTrue(stopped.segments.isEmpty)
        XCTAssertEqual(stopped.finalizeFrom, 0)
        XCTAssertNil(stopped.warning)
        await fulfillment(of: [returned], timeout: 2)
        await latch.release()
        await delivering.value
        await fulfillment(of: [unexpectedSession], timeout: 0.2)
    }

    func testRetryIsPerTrackAndStopRetainsEarliestMissingAudio() async {
        let first = CaptionFixture { start in
            if start >= 1 { throw CaptionFixtureError.transient }
            return update("마이크 시작", start: 0, end: 1)
        }
        let system = CaptionFixture { _ in update("다른 입력", start: 1.2, end: 2) }
        let recovered = CaptionFixture { _ in update("마이크 복구", start: 3, end: 5) }
        let fixtures = CaptionFixtures([first, system, recovered])
        let model = controller { _, _ in try await fixtures.make() }
        var visible: [TranscriptSegment] = []
        let input = model.begin(id: UUID(), modelID: "fixture", language: "ko", source: .mixed) { visible = $0 }
        await deliver(input, at: 0)
        await deliver(input, at: 1)
        await deliver(input, at: 1.2, source: .system)
        await deliver(input, at: 2.99)
        let beforeRetry = await fixtures.count
        XCTAssertEqual(beforeRetry, 2)
        XCTAssertEqual(visible.map(\.text), ["마이크 시작", "다른 입력"])
        await deliver(input, at: 3)
        XCTAssertEqual(visible.map(\.text), ["마이크 시작", "다른 입력", "마이크 복구"])
        let stopped = model.endLive()
        XCTAssertEqual(stopped.segments, visible)
        XCTAssertEqual(stopped.finalizeFrom, 1, "An uncovered gap before recovery must still be finalized from the saved audio.")
        XCTAssertNotNil(stopped.warning)
    }

    func testLateDecodeCannotPublishIntoNextRecording() async {
        let latch = CaptionLatch()
        let started = expectation(description: "Old decoder holds an audio chunk")
        let finished = expectation(description: "Old decoder returned its late result")
        let stale = expectation(description: "Old text appeared after switching recordings")
        stale.isInverted = true
        let old = CaptionFixture { _ in
            started.fulfill()
            await latch.hold()
            finished.fulfill()
            return update("이전 녹음", start: 0, end: 100)
        }
        let new = CaptionFixture { _ in update("새 녹음", start: 0, end: 1) }
        let fixtures = CaptionFixtures([old, new])
        let model = controller { _, _ in try await fixtures.make() }
        let previous = model.begin(id: UUID(), modelID: "fixture", language: "ko") { _ in stale.fulfill() }
        let sending = Task { await deliver(previous, at: 0) }
        await fulfillment(of: [started], timeout: 3)
        _ = model.endLive()
        let next = model.begin(id: UUID(), modelID: "fixture", language: "ko") { rows in
            if rows.contains(where: { $0.text == "이전 녹음" }) { stale.fulfill() }
        }
        await deliver(next, at: 0)
        await latch.release()
        await fulfillment(of: [finished], timeout: 2)
        await sending.value
        await fulfillment(of: [stale], timeout: 0.2)
        let result = model.endLive()
        XCTAssertEqual(result.segments.map(\.text), ["새 녹음"])
        XCTAssertEqual(result.finalizeFrom, 1)
        XCTAssertNil(result.warning)
    }

    func testPendingAvailabilityCannotChangeNextRecordingsModelOrStatus() async {
        let latch = CaptionLatch()
        let started = expectation(description: "Old availability check is suspended")
        let checked = expectation(description: "Old availability result returned")
        let unexpectedPrepare = expectation(description: "Old availability result started loading the wrong model")
        unexpectedPrepare.isInverted = true
        let model = controller(installed: { name in
            if name == "old" {
                started.fulfill()
                await latch.hold()
                checked.fulfill()
            }
            return true
        }, prepare: { name in
            if name == "old" { unexpectedPrepare.fulfill() }
        }) { _, _ in CaptionFixture { _ in nil } }
        let old = model.begin(id: UUID(), modelID: "old", language: "ko") { _ in XCTFail("Old recording published") }
        let sending = Task { await deliver(old, at: 0) }
        await fulfillment(of: [started], timeout: 3)
        _ = model.endLive()
        _ = model.begin(id: UUID(), modelID: "new", language: "en") { _ in XCTFail("Old check published to new recording") }
        let currentStatus = model.captionStatus
        await latch.release()
        await fulfillment(of: [checked], timeout: 2)
        await sending.value
        await fulfillment(of: [unexpectedPrepare], timeout: 0.2)
        XCTAssertEqual(model.captionStatus, currentStatus)
        XCTAssertNil(model.endLive().warning)
    }

    func testMixedRecordingBacksUpToBeginningOfCrossingUtteranceAndKeepsAllWords() async {
        let microphone = CaptionFixture { _ in
            .init(confirmed: [.init(start: 0, end: 7, text: "마이크 확정")],
                  provisional: [.init(start: 7, end: 9, text: "마이크 임시", isFinal: false, origin: .live)])
        }
        let system = CaptionFixture { _ in
            .init(confirmed: [.init(start: 0.2, end: 3.5, text: "시스템 확정")],
                  provisional: [.init(start: 3.5, end: 9.5, text: "시스템 임시", isFinal: false, origin: .live)])
        }
        let fixtures = CaptionFixtures([microphone, system])
        let model = controller { _, _ in try await fixtures.make() }
        let input = model.begin(id: UUID(), modelID: "fixture", language: "ko", source: .mixed) { _ in }
        await deliver(input, at: 0)
        await deliver(input, at: 0.2, source: .system)
        let result = model.endLive()
        XCTAssertEqual(result.segments.map(\.text), ["마이크 확정", "시스템 확정", "시스템 임시", "마이크 임시"])
        XCTAssertEqual(result.finalizeFrom, 0)
        XCTAssertNil(result.warning)
        let words: [(Double, String)] = [(0.1, "마이크"), (0.3, "시스템"), (3.1, "확정"), (3.7, "시스템"),
                                          (6.8, "확정"), (7.1, "마이크"), (8.9, "임시"), (9.3, "임시")]
        XCTAssertEqual(stitchedWords(from: result.finalizeFrom, rows: result.segments, fixtureWords: words),
                       words.map { $0.1 }, "A 3.5 s cut would discard the microphone's first word.")
    }

    func testDisjointSourceFrontiersKeepCompletePrefixAndStartTailAtSlowerEndpoint() async {
        let microphone = CaptionFixture { _ in
            .init(confirmed: [.init(start: 0, end: 1, text: "시작"), .init(start: 4, end: 7, text: "마무리")],
                  provisional: [])
        }
        let system = CaptionFixture { _ in update("중간 응답", start: 2, end: 3.5) }
        let fixtures = CaptionFixtures([microphone, system])
        let model = controller { _, _ in try await fixtures.make() }
        let input = model.begin(id: UUID(), modelID: "fixture", language: "ko", source: .mixed) { _ in }
        await deliver(input, at: 0)
        await deliver(input, at: 2, source: .system)
        let result = model.endLive()
        XCTAssertEqual(result.finalizeFrom, 3.5)
        XCTAssertNil(result.warning)
        let words: [(Double, String)] = [(0.1, "시작"), (2.1, "중간"), (3.0, "응답"), (6.5, "마무리")]
        XCTAssertEqual(stitchedWords(from: result.finalizeFrom, rows: result.segments, fixtureWords: words),
                       words.map { $0.1 })
    }

    /// Mirrors the saved-audio finalizer's whole-segment prefix and supplies only the
    /// words actually audible at/after its requested start time from the synthetic track.
    private func stitchedWords(from cut: Double, rows: [TranscriptSegment], fixtureWords: [(Double, String)]) -> [String] {
        let retained = rows.filter { $0.isFinal && $0.end <= cut }
        let prefix = retained.flatMap { $0.text.split(separator: " ").map(String.init) }
        return prefix + fixtureWords.filter { $0.0 >= cut }.map { $0.1 }
    }

    func testMissingModelBecomesUsableDuringSameRecording() async {
        let fixtures = CaptionFixtures([CaptionFixture { time in update("설치 후 자막", start: time, end: time + 1) }])
        await fixtures.setInstalled(false)
        let model = controller(installed: { _ in await fixtures.installed }) { _, _ in try await fixtures.make() }
        var visible: [TranscriptSegment] = []
        let input = model.begin(id: UUID(), modelID: "fixture", language: "ko") { visible = $0 }
        await deliver(input, at: 0)
        XCTAssertTrue(visible.isEmpty)
        await fixtures.setInstalled(true)
        await deliver(input, at: 1.99)
        XCTAssertTrue(visible.isEmpty)
        await deliver(input, at: 2)
        XCTAssertEqual(visible.map(\.text), ["설치 후 자막"])
        let result = model.endLive()
        XCTAssertEqual(result.finalizeFrom, 0)
        XCTAssertNotNil(result.warning)
    }

    func testCancelledOldPrewarmFailureCannotReplaceLatestModelStatus() async {
        let started = expectation(description: "Previous model is preparing")
        let latch = CaptionLatch()
        let model = controller(prepare: { name in
            if name == "old" {
                started.fulfill()
                await latch.hold()
                throw CaptionFixtureError.transient
            }
        }) { _, _ in CaptionFixture { _ in nil } }
        let oldRefresh = Task { await model.refresh(modelID: "old", summaryModel: .compact, prewarm: true) }
        await fulfillment(of: [started], timeout: 3)
        oldRefresh.cancel()
        await model.refresh(modelID: "new", summaryModel: .compact, prewarm: false)
        let latestStatus = model.status
        XCTAssertTrue(model.installed)
        await latch.release()
        await oldRefresh.value
        XCTAssertEqual(model.status, latestStatus, "A failed previous model must not mark the current model as failed.")
    }
}
