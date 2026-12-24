import Foundation
import HerdrKit
import Models
import Testing

@MainActor
struct HerdrSessionCacheTests {
    private let host = HostConfig(name: "dev", hostname: "dev", username: "test", keyTag: "k")
    private let work = HerdrSession(name: "work", isDefault: false, running: true)

    @Test func aHostTapCanUseTheLastPollWithoutWaitingForAnotherCommand() async {
        var now = Date()
        let cache = HerdrSessionCache(clock: { now })
        #expect(cache.cached(for: host) == nil)
        _ = await cache.sessions(for: host, policy: .poll) { [work] }
        now.addTimeInterval(15)
        let cached = await cache.sessions(for: host) {
            Issue.record("Opening a host should reuse the poll")
            return []
        }
        #expect(cached == [work])
        var edited = host
        edited.hostname = "other"
        #expect(cache.cached(for: edited) == nil)
        now.addTimeInterval(15)
        #expect(cache.cached(for: host) == nil)
    }

    @Test func pollsRefreshKnownSessionsAndBackOffAfterConfirmedAbsence() async {
        var now = Date()
        let cache = HerdrSessionCache(clock: { now })
        _ = await cache.sessions(for: host) { [work] }
        _ = await cache.sessions(for: host, policy: .poll) { [] }
        #expect(cache.cached(for: host) == [])
        now.addTimeInterval(299)
        let absent = await cache.sessions(for: host, policy: .poll) {
            Issue.record("Absent Herdr should not be probed every poll")
            return [work]
        }
        #expect(absent.isEmpty)
        now.addTimeInterval(1)
        #expect(cache.cached(for: host) == nil)
        let refreshed = await cache.sessions(for: host) { [work] }
        #expect(refreshed == [work])
    }

    @Test func manualRefreshBypassesBothCachedAbsenceAndCachedSessions() async {
        let cache = HerdrSessionCache()
        _ = await cache.sessions(for: host) { [] }
        _ = await cache.sessions(for: host, policy: .refresh) { [work] }
        #expect(cache.cached(for: host) == [work])
        _ = await cache.sessions(for: host, policy: .refresh) { [] }
        #expect(cache.cached(for: host) == [])
    }

    @Test func malformedOutputDoesNotHideTheHerdrChoice() async {
        let cache = HerdrSessionCache()
        await #expect(throws: DecodingError.self) {
            try await cache.sessions(for: host) { try Herdr.decodeSessions("connection interrupted") }
        }
        #expect(cache.cached(for: host) == nil)
    }
}
