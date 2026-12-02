import Foundation
import XCTest
@testable import SiftLocal

private final class PendingModelRequest: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

final class LocalModelTests: XCTestCase {
    func testDamagedModelStaysUnavailableAcrossRetriesUntilRepair() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "openai_whisper-tiny"
        let other = "openai_whisper-base"
        let engine = LocalTranscriptionEngine(modelsDirectory: root)
        do {
            try await engine.prepare(modelID: id)
            XCTFail("A missing model prepared unexpectedly.")
        } catch LocalSpeechError.notInstalled {}
        for model in [id, other] {
            for entry in try XCTUnwrap(LocalAssetList.catalog[model]).files {
                let path = root.appendingPathComponent(model).appendingPathComponent(entry.path)
                try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: path)
                let file = try FileHandle(forWritingTo: path)
                try file.truncate(atOffset: UInt64(entry.bytes))
                try file.close()
            }
        }
        let initiallyInstalled = await engine.isInstalled(modelID: id)
        XCTAssertTrue(initiallyInstalled, "A prior not-installed error must not mask new files.")
        do {
            try await engine.prepare(modelID: id)
            XCTFail("Size-matched corrupt files prepared unexpectedly.")
        } catch LocalSpeechError.invalidModel {}
        let installed = await engine.isInstalled(modelID: id)
        let otherInstalled = await engine.isInstalled(modelID: other)
        XCTAssertFalse(installed)
        XCTAssertTrue(otherInstalled)

        // Removing the backing files makes a fresh check return notInstalled. The
        // cached integrity error proves that the retry did not re-read the model.
        try FileManager.default.removeItem(at: root.appendingPathComponent(id))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await engine.download(modelID: id) { _ in }
        }
        do { try await cancelled.value; XCTFail("Cancelled repair succeeded.") } catch is CancellationError {}
        do {
            try await engine.prepare(modelID: id)
            XCTFail("The corrupt installation unexpectedly prepared.")
        } catch LocalSpeechError.invalidModel {}

        // An optional, preinstalled Tiny fixture also exercises successful repair offline.
        if let models = ProcessInfo.processInfo.environment["SIFT_LOCAL_TEST_TINY_MODELS"] {
            let knownGood = try LocalModelStore(directory: URL(fileURLWithPath: models)).validate(id)
            try FileManager.default.copyItem(at: knownGood, to: root.appendingPathComponent(id))
            let beforeRepair = await engine.isInstalled(modelID: id)
            XCTAssertFalse(beforeRepair)
            try await engine.download(modelID: id) { _ in }
            let repaired = await engine.isInstalled(modelID: id)
            XCTAssertTrue(repaired)
        }
    }

    func testStoreReapsOnlyManagedDirectoriesAndProtectsActiveStages() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let stale = root.appendingPathComponent(".sift-asr-partial-" + UUID().uuidString)
        let legacy = root.appendingPathComponent(".partial-" + UUID().uuidString)
        let unrelated = root.appendingPathComponent(".sift-asr-partial-invalid")
        let outside = root.appendingPathComponent("keep")
        for dir in [stale, legacy, unrelated, outside] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let safe = outside.appendingPathComponent("must-survive")
        try Data([1, 2]).write(to: safe)
        let compiled = stale.appendingPathComponent("model.mlmodelc/weights")
        try fm.createDirectory(at: compiled, withIntermediateDirectories: true)
        try Data([4, 5]).write(to: compiled.appendingPathComponent("weight.bin"))
        try fm.createSymbolicLink(at: compiled.appendingPathComponent("nested-link"), withDestinationURL: outside)
        try fm.linkItem(at: safe, to: compiled.appendingPathComponent("shared-inode"))
        let directLink = root.appendingPathComponent(".sift-asr-partial-" + UUID().uuidString)
        try fm.createSymbolicLink(at: directLink, withDestinationURL: outside)
        let regular = root.appendingPathComponent(".sift-asr-partial-" + UUID().uuidString)
        try Data([3]).write(to: regular)
        let store = LocalModelStore(directory: root)
        XCTAssertFalse(fm.fileExists(atPath: stale.path))
        for url in [safe, directLink, legacy, unrelated, regular] { XCTAssertTrue(fm.fileExists(atPath: url.path)) }
        XCTAssertEqual(try Data(contentsOf: safe), Data([1, 2]))

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingModelRequest.self]
        let began = expectation(description: "Download holds staging lock")
        let task = Task { try await store.install("openai_whisper-tiny", configuration: config) { if $0 == 0 { began.fulfill() } } }
        await fulfillment(of: [began], timeout: 5)
        try fm.createDirectory(at: stale, withIntermediateDirectories: false)
        _ = LocalModelStore(directory: root)
        XCTAssertTrue(fm.fileExists(atPath: stale.path), "A second store must leave all stages alone during a download.")
        task.cancel()
        _ = await task.result
        _ = LocalModelStore(directory: root)
        XCTAssertFalse(fm.fileExists(atPath: stale.path))
        XCTAssertTrue(fm.fileExists(atPath: safe.path))
    }

    func testSameLengthCorruptionFailsPinnedDigest() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abc".utf8).write(to: url)
        let sha = LocalAssetFile("fixture", 3, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let git = LocalAssetFile("fixture", 3, "f2ba8f84ab5c1bce84a7b441cb1959cfc7093b7f")
        XCTAssertNoThrow(try LocalModelStore.verify(sha, at: url))
        XCTAssertNoThrow(try LocalModelStore.verify(git, at: url))
        try Data("xyz".utf8).write(to: url)
        XCTAssertThrowsError(try LocalModelStore.verify(sha, at: url))
        XCTAssertThrowsError(try LocalModelStore.verify(git, at: url))
    }

    func testCancelledDownloadCleansStagingWithoutPublishing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalModelStore(directory: root)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingModelRequest.self]
        let started = expectation(description: "Started staged installation")
        let job = Task {
            try await store.install("openai_whisper-tiny", configuration: config) { progress in
                if progress == 0 { started.fulfill() }
            }
        }
        await fulfillment(of: [started], timeout: 5)
        job.cancel()
        do { try await job.value; XCTFail("Cancelled install completed") } catch {}
        XCTAssertFalse(store.installed("openai_whisper-tiny"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }
}
