import Darwin
import Foundation

struct SpeakerRequest: Codable {
    let modelPath: String
    let audioPath: String
}

struct SpeakerResponse: Codable {
    let intervals: [SpeakerInterval]?
    let error: LocalSpeakerError?
}

enum SpeakerHelperProcess {
    static let maxOutputBytes = 16 * 1_024 * 1_024
    static let maxIntervals = 200_000

    static func run(executable: URL, model: URL, audio: URL) async throws -> [SpeakerInterval] {
        let child = CancellableSpeakerProcess()
        let request = SpeakerRequest(modelPath: model.path, audioPath: audio.path)
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[SpeakerInterval], Error>) in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try execute(child, executable: executable, request: request) })
                }
            }
        } onCancel: {
            child.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    private static func execute(_ child: CancellableSpeakerProcess, executable: URL, request: SpeakerRequest) throws -> [SpeakerInterval] {
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let data = try JSONEncoder().encode(request)
        let reader = output.fileHandleForReading, writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try child.launch(process)
        defer {
            try? writer.close()
            try? reader.close()
            child.cancel()
            process.waitUntilExit()
        }

        do {
            try writer.write(contentsOf: data)
            try writer.close()
            var responseData = Data()
            while let block = try reader.read(upToCount: 64 * 1_024), !block.isEmpty {
                guard responseData.count + block.count <= maxOutputBytes else { throw LocalSpeakerError.invalidOutput }
                responseData.append(block)
            }
            process.waitUntilExit()
            try child.checkCancellation()
            guard process.terminationReason == .exit,
                  let response = try? JSONDecoder().decode(SpeakerResponse.self, from: responseData) else {
                throw LocalSpeakerError.inferenceFailed
            }
            if let error = response.error { throw error }
            guard process.terminationStatus == 0, let intervals = response.intervals,
                  intervals.count <= maxIntervals, intervals.allSatisfy(\.isValid) else { throw LocalSpeakerError.invalidOutput }
            return intervals
        } catch {
            try child.checkCancellation()
            throw error
        }
    }
}

private final class CancellableSpeakerProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func launch(_ child: Process) throws {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try child.run()
            process = child
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning {
                // The helper only reads audio and weights; stopping it cannot truncate either.
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    func checkCancellation() throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
        }
    }
}
