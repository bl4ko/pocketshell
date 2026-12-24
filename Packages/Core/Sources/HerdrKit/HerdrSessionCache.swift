import Foundation
import Models

@MainActor
public final class HerdrSessionCache {
    public enum Policy: Sendable { case open, poll, refresh }

    private struct Entry {
        let host: HostConfig
        let checkedAt: Date
        let sessions: [HerdrSession]
    }

    private var entries: [UUID: Entry] = [:]
    private let clock: () -> Date

    public init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
    }

    public func cached(for host: HostConfig) -> [HerdrSession]? {
        guard let entry = entries[host.id], entry.host == host else { return nil }
        let age = clock().timeIntervalSince(entry.checkedAt)
        guard age >= 0, age < (entry.sessions.isEmpty ? 300 : 30) else { return nil }
        return entry.sessions
    }

    public func sessions(
        for host: HostConfig, policy: Policy = .open, load: () async throws -> [HerdrSession]
    ) async rethrows -> [HerdrSession] {
        if let cached = cached(for: host), policy == .open || (policy == .poll && cached.isEmpty) { return cached }
        let started = clock()
        let sessions = try await load()
        if !Task.isCancelled, entries[host.id].map({ $0.checkedAt <= started }) ?? true {
            entries[host.id] = Entry(host: host, checkedAt: started, sessions: sessions)
        }
        return sessions
    }
}
