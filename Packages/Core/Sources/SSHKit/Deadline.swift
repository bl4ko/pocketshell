import Foundation

public struct DeadlineExceeded: Error, CustomStringConvertible {
    public let seconds: Double
    public var description: String { "timed out after \(Int(seconds))s" }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

public func withDeadline<T: Sendable>(
    seconds: Double,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let once = Once()
    let tasks = TaskBox()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            if Task.isCancelled {
                if once.claim() { continuation.resume(throwing: CancellationError()) }
                return
            }
            let work = Task {
                do {
                    let value = try await operation()
                    if once.claim() {
                        tasks.cancelTimer()
                        continuation.resume(returning: value)
                    }
                } catch {
                    if once.claim() {
                        tasks.cancelTimer()
                        continuation.resume(throwing: error)
                    }
                }
            }
            let timer = Task {
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                if once.claim() {
                    work.cancel()
                    continuation.resume(throwing: DeadlineExceeded(seconds: seconds))
                }
            }
            tasks.set(work: work, timer: timer) {
                if once.claim() { continuation.resume(throwing: CancellationError()) }
            }
        }
    } onCancel: {
        tasks.cancelAll()
    }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var onCancel: (@Sendable () -> Void)?
    private var cancelled = false

    func set(work: Task<Void, Never>, timer: Task<Void, Never>, onCancel: @escaping @Sendable () -> Void) {
        let shouldCancel: Bool = lock.withLock {
            self.work = work
            self.timer = timer
            self.onCancel = onCancel
            return cancelled
        }
        if shouldCancel {
            work.cancel()
            timer.cancel()
            onCancel()
        }
    }

    func cancelTimer() {
        let timer = lock.withLock { () -> Task<Void, Never>? in
            let t = self.timer
            self.timer = nil
            self.onCancel = nil
            return t
        }
        timer?.cancel()
    }

    func cancelAll() {
        let triple = lock.withLock { () -> (Task<Void, Never>?, Task<Void, Never>?, (@Sendable () -> Void)?) in
            cancelled = true
            let result = (work, timer, onCancel)
            work = nil
            timer = nil
            onCancel = nil
            return result
        }
        triple.0?.cancel()
        triple.1?.cancel()
        triple.2?()
    }
}

extension SSHConnection {
    public func runBounded<T: Sendable>(
        timeout: Double,
        _ body: @escaping @Sendable (SSHConnection) async throws -> T
    ) async throws -> T {
        do {
            let value = try await withDeadline(seconds: timeout) {
                try await self.connect()
                return try await body(self)
            }
            await disconnect()
            return value
        } catch {
            await disconnect()
            throw error
        }
    }
}
