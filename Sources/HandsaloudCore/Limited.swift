import Foundation

/// Waits for something that may never come back, but only for a while.
///
/// A stuck system call does not react to being cancelled, so it is left behind instead of waited for.
/// Being cancelled ends the wait at once.
public func limited<Value: Sendable>(_ time: Duration, or message: String, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
    let once = Once<Value>()
    let job = Task { do { once.end(.success(try await work())) } catch { once.end(.failure(error)) } }
    let timer = Task {
        try await Task.sleep(for: time)
        once.end(.failure(DesktopError(message)))
        job.cancel()
    }
    defer { timer.cancel() }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { once.begin($0) }
    } onCancel: {
        job.cancel()
        once.end(.failure(CancellationError()))
    }
}

/// Keeps the first answer and ignores the rest.
private final class Once<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, any Error>?
    private var waiting: CheckedContinuation<Value, any Error>?

    func begin(_ continuation: CheckedContinuation<Value, any Error>) {
        let early = lock.withLock { if result == nil { waiting = continuation }; return result }
        if let early { continuation.resume(with: early) }
    }

    func end(_ answer: Result<Value, any Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<Value, any Error>? in
            guard result == nil else { return nil }
            result = answer
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: answer)
    }
}
