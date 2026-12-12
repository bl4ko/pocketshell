import Foundation
import SSHKit
import Testing

struct DeadlineTests {
    @Test func returnsValueBeforeDeadline() async throws {
        let value = try await withDeadline(seconds: 5) { 42 }
        #expect(value == 42)
    }

    @Test(.timeLimit(.minutes(1)))
    func throwsWhenOperationIgnoresCancellation() async throws {
        let release = Gate()
        await #expect(throws: DeadlineExceeded.self) {
            try await withDeadline(seconds: 0.2) {
                await Task.detached { await release.wait() }.value
                return 1
            }
        }
        release.open()
    }

    @Test(.timeLimit(.minutes(1)))
    func lateCompletionAfterDeadlineIsIgnored() async throws {
        let release = Gate()
        let finished = Gate()
        await #expect(throws: DeadlineExceeded.self) {
            try await withDeadline(seconds: 0.1) {
                await Task.detached { await release.wait() }.value
                finished.open()
                return 1
            }
        }
        release.open()
        await finished.wait()
    }

    @Test func fastSuccessDoesNotWaitForDeadline() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let value = try await withDeadline(seconds: 60) { 7 }
        #expect(value == 7)
        #expect(clock.now - start < .seconds(30))
    }

    @Test func propagatesOperationError() async {
        struct Boom: Error {}
        await #expect(throws: Boom.self) {
            try await withDeadline(seconds: 5) { throw Boom() }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func parentCancellationThrowsCancellationErrorNotDeadlineExceeded() async {
        let started = Gate()
        let release = Gate()
        let task = Task<Int, Error> {
            try await withDeadline(seconds: 30) {
                started.open()
                await Task.detached { await release.wait() }.value
                return 1
            }
        }
        await started.wait()
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        release.open()
    }
}

final class Gate: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        (stream, continuation) = AsyncStream<Void>.makeStream()
    }

    func open() {
        continuation.finish()
    }

    func wait() async {
        for await _ in stream {}
    }
}
