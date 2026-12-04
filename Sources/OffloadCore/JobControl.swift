import Foundation

/// Cooperative pause, resume, and cancel checked between chunks and files.
public actor JobControl {
    public enum State: String, Sendable, Equatable {
        case running
        case paused
        case cancelled
    }

    private var state: State = .running
    private var waiters: [CheckedContinuation<Void, Error>] = []

    public init() {}

    public func pause() {
        if state == .running {
            state = .paused
        }
    }

    public func resume() {
        guard state == .paused else { return }
        state = .running
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    public func cancel() {
        state = .cancelled
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(throwing: OffloadError.cancelled)
        }
    }

    public func phase() -> State { state }

    public func checkpoint() async throws {
        if state == .cancelled {
            throw OffloadError.cancelled
        }
        if state == .paused {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(continuation)
            }
        }
    }
}
