import Foundation

public protocol PooledSSHConnection: AnyObject, Sendable {
    var isConnected: Bool { get async }
    func probeAlive(timeout: Double) async throws -> Bool
    func disconnect() async
}

extension SSHConnection: PooledSSHConnection {}

public actor SSHConnectionPool<Connection: PooledSSHConnection> {
    private struct Slot {
        let connection: Connection
        var leases: Int
    }

    private let maxLeasesPerConnection: Int
    private let dial: @Sendable () async throws -> Connection
    private var slots: [Slot] = []
    private var inFlightDial: (id: UUID, task: Task<Connection, Error>)?
    private var dialWaiters = 0
    private var inFlightProbes: [ObjectIdentifier: Task<Bool, Error>] = [:]
    private var lastCloneCleanup: Date?

    public init(maxLeasesPerConnection: Int = 4, dial: @escaping @Sendable () async throws -> Connection) {
        self.maxLeasesPerConnection = max(1, maxLeasesPerConnection)
        self.dial = dial
    }

    public var slotCount: Int { slots.count }

    public func leaseCount(for connection: Connection) -> Int {
        slots.first { $0.connection === connection }?.leases ?? 0
    }

    public func acquire() async throws -> Connection {
        while true {
            try Task.checkCancellation()
            let candidates = slots.filter { $0.leases < maxLeasesPerConnection }.map(\.connection)
            for candidate in candidates {
                if await candidate.isConnected,
                    let index = slots.firstIndex(where: { $0.connection === candidate }),
                    slots[index].leases < maxLeasesPerConnection
                {
                    slots[index].leases += 1
                    return candidate
                }
            }
            let existingConnections = slots.map(\.connection)
            var dead: [Connection] = []
            for conn in existingConnections {
                if !(await conn.isConnected),
                    let index = slots.firstIndex(where: { $0.connection === conn })
                {
                    dead.append(slots.remove(at: index).connection)
                }
            }
            for conn in dead {
                await conn.disconnect()
            }

            let dialTask: Task<Connection, Error>
            if let existing = inFlightDial {
                dialTask = existing.task
            } else {
                let dialID = UUID()
                let dial = self.dial
                let task = Task<Connection, Error> {
                    do {
                        let connection = try await dial()
                        try await self.finishDial(id: dialID, connection: connection)
                        return connection
                    } catch {
                        self.failDial(id: dialID)
                        throw error
                    }
                }
                inFlightDial = (dialID, task)
                dialTask = task
            }

            dialWaiters += 1
            let connection: Connection
            do {
                connection = try await dialTask.value
            } catch {
                dialWaiters = max(0, dialWaiters - 1)
                await pruneUnleasedSlotsIfIdle()
                throw error
            }
            dialWaiters = max(0, dialWaiters - 1)
            if Task.isCancelled {
                await pruneUnleasedSlotsIfIdle()
                throw CancellationError()
            }
            if await connection.isConnected,
                let index = slots.firstIndex(where: { $0.connection === connection }),
                slots[index].leases < maxLeasesPerConnection
            {
                slots[index].leases += 1
                await pruneUnleasedSlotsIfIdle()
                return connection
            }
            await pruneUnleasedSlotsIfIdle()
        }
    }

    private func finishDial(id: UUID, connection: Connection) async throws {
        guard inFlightDial?.id == id else {
            await connection.disconnect()
            throw CancellationError()
        }
        inFlightDial = nil
        slots.append(Slot(connection: connection, leases: 0))
    }

    private func failDial(id: UUID) {
        if inFlightDial?.id == id {
            inFlightDial = nil
        }
    }

    private func pruneUnleasedSlotsIfIdle() async {
        guard dialWaiters == 0 else { return }
        var unleased: [Connection] = []
        for index in slots.indices.reversed() where slots[index].leases <= 0 {
            unleased.append(slots.remove(at: index).connection)
        }
        for connection in unleased {
            await connection.disconnect()
        }
    }

    public func probe(_ connection: Connection, timeout: Double = 5) async throws -> Bool {
        let id = ObjectIdentifier(connection)
        if let existing = inFlightProbes[id] {
            return try await existing.value
        }
        let task = Task<Bool, Error> {
            try await connection.probeAlive(timeout: timeout)
        }
        inFlightProbes[id] = task
        defer {
            if inFlightProbes[id] == task {
                inFlightProbes.removeValue(forKey: id)
            }
        }
        return try await task.value
    }

    public func release(_ connection: Connection) async {
        guard let index = slots.firstIndex(where: { $0.connection === connection }) else {
            await connection.disconnect()
            return
        }
        slots[index].leases -= 1
        if slots[index].leases <= 0 {
            let removed = slots.remove(at: index).connection
            inFlightProbes.removeValue(forKey: ObjectIdentifier(removed))?.cancel()
            await removed.disconnect()
        }
    }

    public func invalidate(_ connection: Connection) async {
        inFlightProbes.removeValue(forKey: ObjectIdentifier(connection))?.cancel()
        if let index = slots.firstIndex(where: { $0.connection === connection }) {
            slots.remove(at: index)
        }
        await connection.disconnect()
    }

    public func shouldCleanupClones(now: Date = Date(), interval: TimeInterval = 60) -> Bool {
        if let last = lastCloneCleanup, now.timeIntervalSince(last) < interval { return false }
        lastCloneCleanup = now
        return true
    }

    public func disconnectAll() async {
        inFlightDial?.task.cancel()
        inFlightDial = nil
        for probe in inFlightProbes.values { probe.cancel() }
        inFlightProbes = [:]
        let all = slots.map(\.connection)
        slots = []
        for connection in all {
            await connection.disconnect()
        }
    }
}
