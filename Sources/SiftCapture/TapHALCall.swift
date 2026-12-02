import Foundation

/// HAL calls may block synchronously in an audio-server IPC. Only the waiting caller times out.
/// The serial worker keeps its resources until the call and any late rollback have returned.
final class TapHALCall: @unchecked Sendable {
    let queue = DispatchQueue(label: "Sift.capture.system-tap-control", qos: .userInitiated)
    private let lock = NSLock()
    private var occupied = false

    func perform(timeout: DispatchTimeInterval, message: String,
                 operation: @escaping @Sendable (() throws -> Void) throws -> Void,
                 rollbackIfLate: @escaping @Sendable () -> Void = {}) async throws {
        let admitted = lock.withLock {
            guard !occupied else { return false }
            occupied = true
            return true
        }
        guard admitted else {
            throw CaptureFailure("이전 시스템 오디오 요청이 아직 macOS에서 응답하지 않았습니다. 잠시 후 다시 시도해 주세요.")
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
        try await withTaskCancellationHandler {
            for try await _ in reply.stream {}
            try Task.checkCancellation()
        } onCancel: { reply.abandon(CancellationError()) }
    }

    /// The stream buffers a terminal result even when cancellation or completion races registration.
    private final class Reply: @unchecked Sendable {
        let stream: AsyncThrowingStream<Void, Error>
        private let continuation: AsyncThrowingStream<Void, Error>.Continuation
        private let lock = NSLock()
        private var resolved = false
        private var abandoned: Error?

        init() { (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream() }

        func abandon(_ error: Error) {
            lock.withLock {
                guard !resolved else { return }
                resolved = true
                abandoned = error
                continuation.finish(throwing: error)
            }
        }

        func check() throws {
            if let error = lock.withLock({ abandoned }) { throw error }
        }

        func finish(_ result: Result<Void, Error>, beforeReply: () -> Void) -> Bool {
            lock.withLock {
                guard !resolved else { return false }
                resolved = true
                beforeReply()
                switch result {
                case .success: continuation.finish()
                case .failure(let error): continuation.finish(throwing: error)
                }
                return true
            }
        }
    }
}
