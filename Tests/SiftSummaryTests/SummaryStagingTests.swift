import Darwin
import Foundation
import XCTest
@testable import SiftSummary

final class SummaryStagingTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testNextLaunchRemovesOnlyRegularManagedStages() throws {
        let directory = try temporaryDirectory()
        let orphan = directory.appendingPathComponent(".sift-summary-\(UUID().uuidString).download")
        let legacy = directory.appendingPathComponent(".\(UUID().uuidString).download")
        let ordinary = directory.appendingPathComponent("saved.gguf")
        let malformed = directory.appendingPathComponent(".sift-summary-other.download")
        for file in [orphan, legacy, ordinary, malformed] { try Data([1]).write(to: file) }
        let alias = directory.appendingPathComponent(".sift-summary-\(UUID().uuidString).download")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: ordinary)
        let nested = directory.appendingPathComponent(".sift-summary-\(UUID().uuidString).download")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let linkedRoot = directory.appendingPathComponent("linked-root")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: directory)

        _ = LocalSummaryService(modelsDirectory: linkedRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
        _ = LocalSummaryService(modelsDirectory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        for file in [legacy, ordinary, malformed] { XCTAssertEqual(try Data(contentsOf: file), Data([1])) }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path), ordinary.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))
    }

    func testSecondServiceLeavesSameProcessDownloadIntact() async throws {
        let directory = try temporaryDirectory()
        let stage = try await SummaryStaging.withStage(in: directory) { url in
            try Data([2]).write(to: url)
            _ = LocalSummaryService(modelsDirectory: directory)
            XCTAssertEqual(try Data(contentsOf: url), Data([2]))
            return url
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    }

    func testSeparateProcessCrashReleasesOwnershipForNextLaunch() throws {
        let directory = try temporaryDirectory()
        let stage = directory.appendingPathComponent(".sift-summary-\(UUID().uuidString).download")
        let ready = Pipe()
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        owner.arguments = ["-MFcntl=:DEFAULT,:flock", "-e", """
        sysopen(my $dir, $ARGV[0], O_RDONLY) or die $!;
        flock($dir, LOCK_SH) or die $!;
        sysopen(my $stage, $ARGV[1], O_WRONLY | O_CREAT | O_EXCL, 0600) or die $!;
        print {$stage} "owned"; close($stage);
        $| = 1; print "1"; sleep 30;
        """, directory.path, stage.path]
        owner.standardOutput = ready
        try owner.run()
        defer {
            if owner.isRunning { kill(owner.processIdentifier, SIGKILL); owner.waitUntilExit() }
        }
        XCTAssertEqual(try ready.fileHandleForReading.read(upToCount: 1), Data("1".utf8))
        _ = LocalSummaryService(modelsDirectory: directory)
        XCTAssertEqual(try String(contentsOf: stage, encoding: .utf8), "owned")
        kill(owner.processIdentifier, SIGKILL)
        owner.waitUntilExit()
        _ = LocalSummaryService(modelsDirectory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    }
}
