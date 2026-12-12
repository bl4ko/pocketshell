import Foundation
import Testing

@testable import SSHKit

private actor FakePooledConnection: PooledSSHConnection {
    private var connected = true
    private var probeResult = true
    private var probeDelay: Duration = .zero
    private(set) var probeCount = 0
    private(set) var disconnectCount = 0

    init(connected: Bool = true, probeResult: Bool = true, probeDelay: Duration = .zero) {
        self.connected = connected
        self.probeResult = probeResult
        self.probeDelay = probeDelay
    }

    var isConnected: Bool { connected }

    func setConnected(_ value: Bool) { connected = value }
    func setProbeResult(_ value: Bool) { probeResult = value }

    func probeAlive(timeout: Double) async throws -> Bool {
        probeCount += 1
        if probeDelay > .zero {
            try await Task.sleep(for: probeDelay)
        }
        return connected && probeResult
    }

    func disconnect() async {
        connected = false
        disconnectCount += 1
    }
}

struct SSHConnectionPoolTests {
    @Test func coalescesConcurrentDialsAndCapsLeasesPerConnection() async throws {
        actor Counter {
            var dials = 0
            func next() -> Int {
                dials += 1
                return dials
            }
        }
        let counter = Counter()
        let pool = SSHConnectionPool<FakePooledConnection>(maxLeasesPerConnection: 2) {
            _ = await counter.next()
            try await Task.sleep(for: .milliseconds(20))
            return FakePooledConnection()
        }

        async let a = pool.acquire()
        async let b = pool.acquire()
        let (first, second) = try await (a, b)
        #expect(first === second)
        #expect(await counter.dials == 1)
        #expect(await pool.leaseCount(for: first) == 2)

        let third = try await pool.acquire()
        #expect(third !== first)
        #expect(await counter.dials == 2)
        #expect(await pool.slotCount == 2)

        await pool.disconnectAll()
        #expect(await first.disconnectCount == 1)
        #expect(await third.disconnectCount == 1)
    }

    @Test func coalescesConcurrentProbesAndDoesNotDisconnectOnFailure() async throws {
        let conn = FakePooledConnection(probeResult: false, probeDelay: .milliseconds(30))
        let pool = SSHConnectionPool<FakePooledConnection>(maxLeasesPerConnection: 4) { conn }
        let leased = try await pool.acquire()

        async let p1 = pool.probe(leased, timeout: 5)
        async let p2 = pool.probe(leased, timeout: 5)
        async let p3 = pool.probe(leased, timeout: 5)
        let results = try await [p1, p2, p3]
        #expect(results == [false, false, false])
        #expect(await conn.probeCount == 1)
        #expect(await conn.disconnectCount == 0)
    }

    @Test func releaseDisconnectsOnlyWhenLastLeaseEnds() async throws {
        let conn = FakePooledConnection()
        let pool = SSHConnectionPool<FakePooledConnection>(maxLeasesPerConnection: 4) { conn }
        let a = try await pool.acquire()
        let b = try await pool.acquire()
        #expect(a === b)

        await pool.release(a)
        #expect(await conn.disconnectCount == 0)
        #expect(await pool.slotCount == 1)

        await pool.release(b)
        #expect(await conn.disconnectCount == 1)
        #expect(await pool.slotCount == 0)
    }

    @Test func invalidateRemovesAndDisconnectsSharedConnection() async throws {
        let conn = FakePooledConnection()
        let pool = SSHConnectionPool<FakePooledConnection>(maxLeasesPerConnection: 4) { conn }
        let a = try await pool.acquire()
        _ = try await pool.acquire()

        await pool.invalidate(a)
        #expect(await conn.disconnectCount == 1)
        #expect(await pool.slotCount == 0)
    }
}
