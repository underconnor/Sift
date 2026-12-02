import Foundation

/// HAL calls may block synchronously in an audio-server IPC. Only the waiting caller times out.
/// The serial worker keeps its resources until the call and any late rollback have returned.
final class AudioDeviceCall: @unchecked Sendable {
    let queue: DispatchQueue
    private let busyMessage: String
    private let lock = NSLock()
    private var occupied = false

    init(label: String, busyMessage: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
        self.busyMessage = busyMessage
    }

    func perform(timeout: DispatchTimeInterval, message: String, cancellable: Bool = true,
                 operation: @escaping @Sendable (() throws -> Void) throws -> Void,
                 rollbackIfLate: @escaping @Sendable () -> Void = {}) async throws {
        if cancellable { try Task.checkCancellation() }
        let admitted = lock.withLock {
            guard !occupied else { return false }
            occupied = true
            return true
        }
        guard admitted else {
            throw CaptureFailure(busyMessage)
        }
        let reply = Reply()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [weak reply] in
            reply?.abandon(CaptureFailure(message))
        }
        queue.async {
            let result = Result {
                try reply.check()
                try operation(reply.check)
            }
            if !reply.finish(result, beforeReply: { self.lock.withLock { self.occupied = false } }) {
                rollbackIfLate()
                self.lock.withLock { self.occupied = false }
            }
        }
        if cancellable {
            try await withTaskCancellationHandler { try await reply.value() }
                onCancel: { reply.abandon(CancellationError()) }
        } else {
            try await reply.value()
        }
    }

    // Exactly one side gets ownership. If success wins a cancellation race the caller
    // receives success, so its normal shutdown path still owns the active device.
    private final class Reply: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<Void, Error>?
        private var continuation: CheckedContinuation<Void, Error>?
        private var abandoned: Error?

        func value() async throws {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if let result { continuation.resume(with: result) }
                    else { self.continuation = continuation }
                }
            }
        }

        func abandon(_ error: Error) {
            lock.withLock {
                guard result == nil else { return }
                abandoned = error
                resolve(.failure(error))
            }
        }

        func check() throws {
            if let error = lock.withLock({ abandoned }) { throw error }
        }

        func finish(_ result: Result<Void, Error>, beforeReply: () -> Void) -> Bool {
            lock.withLock {
                guard self.result == nil else { return false }
                beforeReply()
                resolve(result)
                return true
            }
        }

        private func resolve(_ result: Result<Void, Error>) {
            self.result = result
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}
