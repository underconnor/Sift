import CryptoKit
import Darwin
import Foundation

enum SummaryFiles {
    struct Identity: Codable, Equatable {
        let bytes: Int64
        let inode: UInt64
        let modified: Date
    }

    struct Receipt: Codable {
        let checksum: String
        let identity: Identity
    }

    static func identity(_ url: URL) throws -> Identity {
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        guard values[.type] as? FileAttributeType == .typeRegular,
              let bytes = values[.size] as? NSNumber,
              let inode = values[.systemFileNumber] as? NSNumber,
              let modified = values[.modificationDate] as? Date else { throw LocalSummaryError.modelMissing }
        return Identity(bytes: bytes.int64Value, inode: inode.uint64Value, modified: modified)
    }

    static func verify(_ url: URL, bytes: Int64, hash: String) async throws {
        guard try identity(url).bytes == bytes else { throw LocalSummaryError.checksum }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var digest = SHA256()
        while true {
            try Task.checkCancellation()
            guard let part = try reader.read(upToCount: 4 * 1024 * 1024), !part.isEmpty else { break }
            digest.update(data: part)
        }
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == hash else { throw LocalSummaryError.checksum }
    }

    static func isVerified(_ model: LocalSummaryModel, at url: URL) -> Bool {
        guard let current = try? identity(url), current.bytes == model.downloadBytes,
              let data = try? Data(contentsOf: url.appendingPathExtension("verified")),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data) else { return false }
        return receipt.checksum == model.checksum && receipt.identity == current
    }

    static func writeReceipt(_ model: LocalSummaryModel, at url: URL) throws {
        let receipt = Receipt(checksum: model.checksum, identity: try identity(url))
        try JSONEncoder().encode(receipt).write(to: url.appendingPathExtension("verified"), options: .atomic)
    }
}

/// A session-level download delegate receives progress and owns the temporary file while it is valid.
final class SummaryDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let total: Int64
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var cancelled = false
    // URLSession delivers these two delegate callbacks on a serial queue.
    private var previousPercent = 0
    private var fileResult: Result<Void, Error>?

    init(total: Int64, destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.total = total
        self.destination = destination
        self.progress = progress
    }

    func fetch(_ url: URL, configuration: URLSessionConfiguration) async throws {
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Void, Error>) in
                    lock.withLock {
                        guard !cancelled else { waiting.resume(throwing: CancellationError()); return }
                        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                        let download = session.downloadTask(with: url)
                        continuation = waiting
                        task = download
                        download.resume()
                    }
                }
            } onCancel: {
                self.lock.withLock { self.cancelled = true; self.task?.cancel() }
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        fileResult = Result {
            guard let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                throw LocalSummaryError.download((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            try FileManager.default.moveItem(at: location, to: destination)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result = error.map { Result<Void, Error>.failure($0) } ?? fileResult ?? .failure(LocalSummaryError.download(0))
        let waiting = lock.withLock {
            let waiting = continuation
            continuation = nil
            self.task = nil
            return waiting
        }
        session.finishTasksAndInvalidate()
        waiting?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let percent = Int(min(99, Double(totalBytesWritten) * 100 / Double(total)))
        if percent > previousPercent {
            previousPercent = percent
            progress(Double(percent) / 100)
        }
    }
}
