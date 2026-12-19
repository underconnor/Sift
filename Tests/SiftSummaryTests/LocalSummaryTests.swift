import Foundation
import Network
import SiftCore
import XCTest
@testable import SiftSummary

final class LocalSummaryTests: XCTestCase {
    private final class FirstTransfer: @unchecked Sendable {
        let received = XCTestExpectation(description: "Native downloader reported bytes in flight")
        private let lock = NSLock()
        private var observed = false

        func receive(_ fraction: Double) {
            guard fraction > 0, fraction < 1 else { return }
            lock.withLock {
                if !observed { observed = true; received.fulfill() }
            }
        }
    }

    func testChunkingPreservesEveryScalarOfLongBilingualTranscript() throws {
        let transcript = String(repeating: "[00:12] 10월 회의\nAction on Friday. ", count: 400)
        let chunks = SummaryText.chunks(transcript, maximumBytes: 120)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.utf8.count <= 120 })
        XCTAssertEqual(chunks.joined(), transcript)
    }

    func testCondensationFlagReflectsOriginalSectionCount() async throws {
        for (input, expectedCalls) in [(String(repeating: "a", count: 6_000), 1),
                                        (String(repeating: "a", count: 6_001), 3)] {
            var calls = 0
            let result = try await LocalSummaryService.summarizeSections(input) { _, finalPass in
                calls += 1
                XCTAssertEqual(finalPass, calls == expectedCalls)
                return LocalSummaryResult(title: "Title \(calls)", summary: "Summary \(calls)")
            }
            XCTAssertEqual(calls, expectedCalls)
            XCTAssertEqual(result.condensedFromSections, expectedCalls > 1)
            XCTAssertEqual(result.title, "Title \(calls)")
            XCTAssertEqual(result.summary, "Summary \(calls)")
        }
    }

    func testResponseRequiresBothFieldsAndRejectsTruncatedOutput() throws {
        let source = "지민: 금요일에 발표하겠습니다."
        let value = try SummaryText.parse(#"{"title":"일정","points":[{"quote":"금요일에 발표하겠습니다","fact":"금요일에 발표한다."}]}"#, source: source)
        XCTAssertEqual(value.title, "일정")
        XCTAssertEqual(value.summary, "금요일에 발표한다.")
        XCTAssertThrowsError(try SummaryText.parse(#"{"title":"제목","points":[]}"#, source: source))
        XCTAssertThrowsError(try SummaryText.parse(#"{"title":"제목","points":"미완"#, source: source))
        XCTAssertThrowsError(try SummaryText.parse(#"{"title":"제목","points":[{"quote":"없는 발화","fact":"담당자가 지민이다."}]}"#, source: source))
    }

    func testFileVerificationRejectsIncorrectChecksumForRightSizedFile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try await SummaryFiles.verify(url, bytes: 3, hash: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        do {
            try await SummaryFiles.verify(url, bytes: 3, hash: String(repeating: "0", count: 64))
            XCTFail("An invalid model must be rejected")
        } catch is LocalSummaryError {}
    }

    func testInstallRefusesInsufficientDiskSpaceBeforeTransfer() throws {
        let size = LocalSummaryModel.balanced.downloadBytes
        XCTAssertThrowsError(try LocalSummaryService.checkSpace(required: size, available: size - 1)) { error in
            guard case let LocalSummaryError.diskSpace(required, available) = error else { return XCTFail("Expected a storage error") }
            XCTAssertEqual(required, 5_027_783_488)
            XCTAssertEqual(available, size - 1)
        }
        try LocalSummaryService.checkSpace(required: size, available: size)
        XCTAssertTrue(LocalSummaryModel.balanced.provenanceID.contains("Qwen3-8B-Q4_K_M.gguf#sha256=d98cdcbd"))
        XCTAssertTrue(LocalSummaryModel.balanced.provenanceID.contains("@7c41481f57"))
        XCTAssertNotEqual(LocalSummaryModel.balanced.provenanceID, LocalSummaryModel.compact.provenanceID)
    }

    func testNativeDownloadWritesOnlySuccessfulResponseToStagingFile() async throws {
        for status in [200, 503] {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let server = try NWListener(using: parameters)
            let queue = DispatchQueue(label: "sift.summary.test.http")
            let ready = expectation(description: "Local fixture server is listening")
            server.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
            server.newConnectionHandler = { connection in
                connection.start(queue: queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                    let response = "HTTP/1.1 \(status) Fixture\r\nContent-Length: 3\r\nConnection: close\r\n\r\nabc"
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            server.start(queue: queue)
            defer { server.cancel() }
            await fulfillment(of: [ready], timeout: 5)
            let port = try XCTUnwrap(server.port)
            let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port.rawValue)/fixture"))
            let stage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: stage) }
            let transfer = SummaryDownload(total: 3, destination: stage) { _ in }
            if status == 200 {
                try await transfer.fetch(endpoint, configuration: .ephemeral)
                XCTAssertEqual(try Data(contentsOf: stage), Data("abc".utf8))
            } else {
                do { try await transfer.fetch(endpoint, configuration: .ephemeral); XCTFail("Expected a failed response") }
                catch LocalSummaryError.download(let code) { XCTAssertEqual(code, status) }
                XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
            }
        }
    }

    func testCompactSummaryUsesSpokenQuantityWhenModelParaphrasesItIncorrectly() throws {
        let source = "The order is six notebooks. 지민: 파란 공책 여섯 권입니다."
        let output = #"{"title":"Notebooks","points":[{"quote":"파란 공책 여섯 권입니다.","fact":"The speaker confirmed five notebooks."}]}"#
        let result = try SummaryText.parse(output, source: source, useSourceExcerpts: true)
        XCTAssertEqual(result.summary, "파란 공책 여섯 권입니다.")
    }

    func testStyleLimitsDistinctSupportedPoints() throws {
        let rows = (1...9).map { ["quote": "항목 \($0)입니다.", "fact": "항목 \($0)이다."] }
        let source = rows.map { $0["quote"]! }.joined(separator: "\n")
        let answer = ["title": "합성 예시", "points": [rows[0]] + rows] as [String: Any]
        let output = String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
        for (style, limit) in [(SummaryStyle.concise, 2), (.standard, 5), (.detailed, 8)] {
            let summary = try SummaryText.parse(output, source: source, style: style).summary
            XCTAssertEqual(summary.components(separatedBy: "\n"), (1...limit).map { "• 항목 \($0)이다." })
        }
    }

    func testBalancedSummaryKeepsTheSourceWhenAnUnspokenAcronymIsAdded() throws {
        let source = "프린터는 접수된 순서대로 출력합니다."
        let output = #"{"title":"인쇄 순서","points":[{"quote":"프린터는 접수된 순서대로 출력합니다.","fact":"프린터는 FIFO 방식입니다."}]}"#
        XCTAssertEqual(try SummaryText.parse(output, source: source).summary, source)
    }

    func testBalancedOutputPreservesSpokenQuantityWhenFactIntroducesANumber() throws {
        let source = "예산은 37,000원으로 동결합니다."
        let output = #"{"title":"예산 동결","points":[{"quote":"예산은 37,000원으로 동결합니다.","fact":"예산을 73,000원으로 동결한다."}]}"#
        XCTAssertEqual(try SummaryText.parse(output, source: source).summary, source)
    }

    func testEmptyInputRequiresNeitherRuntimeNorDownload() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = LocalSummaryService(modelsDirectory: missing, runtimeURL: missing)
        do {
            _ = try await service.generate(transcript: " \n", language: "ko", model: .balanced)
            XCTFail("Empty transcripts cannot be summarized")
        } catch LocalSummaryError.emptyTranscript {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testCancellationStopsActiveHelperAndSurfacesCancellation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("slow-summary")
        try "#!/bin/sh\ncat >/dev/null\ntouch started\nexec /bin/sleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let worker = Task {
            try await SummaryRuntime.run(executable: script, model: script, prompt: "Synthetic", instructions: "Test")
        }
        let marker = directory.appendingPathComponent("started")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: marker.path), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        let cancellationTime = clock.now
        worker.cancel()
        do {
            _ = try await worker.value
            XCTFail("Cancelled work must not return a summary")
        } catch is CancellationError {}
        XCTAssertLessThan(cancellationTime.duration(to: clock.now), .seconds(3))
    }

    func testRealOfflineSummaryOfSyntheticBilingualMeeting() async throws {
        guard ProcessInfo.processInfo.environment["SIFT_TEST_REAL_SUMMARY"] == "1",
              let helper = ProcessInfo.processInfo.environment["SIFT_TEST_SUMMARY_HELPER"] else {
            throw XCTSkip("Requires the installed official GGUF and packaged llama-completion helper.")
        }
        let service = LocalSummaryService(runtimeURL: URL(fileURLWithPath: helper))
        let transcript = """
        [00:00] 지민: 오늘은 오로라 프로젝트의 일정만 정하겠습니다.
        [00:07] Alex: The Aurora demonstration will be on Friday. The budget remains 37,000 won.
        [00:15] 지민: 네, 금요일에 시연하고 예산은 37,000원으로 유지합니다.
        """
        let result = try await service.generate(transcript: transcript, language: "ko", model: .balanced)
        XCTAssertFalse(result.title.isEmpty)
        XCTAssertTrue(result.summary.contains("금요일") || result.summary.localizedCaseInsensitiveContains("Friday"))
        XCTAssertTrue(result.summary.contains("37,000") || result.summary.contains("37000") || result.summary.contains("3만 7천"))
        XCTAssertFalse(result.summary.contains("책임") || result.summary.contains("실행에 옮"))
        print("Synthetic fixture title: \(result.title)\nSynthetic fixture summary: \(result.summary)")
    }

    func testOptInDownloadAndInferenceWithCompactModel() async throws {
        guard ProcessInfo.processInfo.environment["SIFT_TEST_COMPACT_INSTALL"] == "1",
              let helper = ProcessInfo.processInfo.environment["SIFT_TEST_SUMMARY_HELPER"] else {
            throw XCTSkip("Explicit opt-in downloads the official 2.5 GB model to a temporary library.")
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let service = LocalSummaryService(modelsDirectory: temporary, runtimeURL: URL(fileURLWithPath: helper))
        XCTAssertFalse(service.isInstalled(.compact))
        try await service.install(.compact) { _ in }
        XCTAssertTrue(service.isInstalled(.compact))
        let result = try await service.generate(transcript: "Mina: We will deliver six blue notebooks on Monday. 지민: 네, 파란 공책 여섯 권입니다.",
                                                language: "en", model: .compact)
        XCTAssertTrue(result.summary.localizedCaseInsensitiveContains("Monday"))
        XCTAssertTrue(result.summary.localizedCaseInsensitiveContains("six") || result.summary.contains("6"))
        XCTAssertFalse(result.summary.localizedCaseInsensitiveContains("five"))
        print("Synthetic compact output: \(result.title) | \(result.summary)")
    }

    func testOptInCancelActiveDownloadLeavesNoInstalledModel() async throws {
        guard ProcessInfo.processInfo.environment["SIFT_TEST_DOWNLOAD_CANCEL"] == "1" else {
            throw XCTSkip("Explicit opt-in starts and cancels an official model transfer.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = LocalSummaryService(modelsDirectory: directory)
        let transfer = FirstTransfer()
        let task = Task { try await service.install(.compact) { transfer.receive($0) } }
        await fulfillment(of: [transfer.received], timeout: 90)
        task.cancel()
        do {
            try await task.value
            XCTFail("Cancelled transfer must not install a model")
        } catch is CancellationError {}
        XCTAssertFalse(service.isInstalled(.compact))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }
}
