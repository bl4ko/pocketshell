import Foundation
import Models

public protocol MonitorConnection: AnyObject, Sendable {
    var isConnected: Bool { get async }
    func exec(_ command: String) async throws -> String
    func disconnect() async
}

extension SSHConnection: MonitorConnection {}

@MainActor
public final class MonitorConnections {
    public typealias Connector = @MainActor (HostConfig) async -> (any MonitorConnection)?

    private final class Entry {
        let host: HostConfig
        let dial: Task<(any MonitorConnection)?, Never>
        var ready: (any MonitorConnection)?
        var waiters = 0

        @MainActor
        init(host: HostConfig, connector: @escaping Connector) {
            self.host = host
            dial = Task { await connector(host) }
        }
    }

    private let connector: Connector
    private var entries: [UUID: Entry] = [:]

    public init(connector: @escaping Connector) {
        self.connector = connector
    }

    public func existing(for id: UUID) async -> (any MonitorConnection)? {
        guard let entry = entries[id], let ready = entry.ready, await ready.isConnected,
            entries[id] === entry, !Task.isCancelled
        else { return nil }
        return ready
    }

    public func connection(for host: HostConfig) async -> (any MonitorConnection)? {
        guard !Task.isCancelled else { return nil }
        while let entry = entries[host.id], entry.host == host {
            guard let ready = entry.ready else { return await finishDial(entry) }
            let active = await ready.isConnected
            guard !Task.isCancelled, let current = entries[host.id], current.host == host else { return nil }
            if current !== entry { continue }
            if active { return ready }
            break
        }
        remove(host.id)
        let entry = Entry(host: host, connector: connector)
        entries[host.id] = entry
        return await finishDial(entry)
    }

    private func finishDial(_ entry: Entry) async -> (any MonitorConnection)? {
        entry.waiters += 1
        let connection = await entry.dial.value
        entry.waiters -= 1
        let id = entry.host.id
        if entries[id] === entry, !Task.isCancelled, let connection {
            entry.ready = connection
            return connection
        }
        // A cancelled poll must not close a connection the workspace sync still needs.
        if entry.waiters == 0, entry.ready == nil {
            if entries[id] === entry { entries[id] = nil }
            await connection?.disconnect()
        }
        return nil
    }

    public func disconnect(except retained: Set<UUID> = []) {
        for id in entries.keys where !retained.contains(id) {
            remove(id)
        }
    }

    private func remove(_ id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.dial.cancel()
        if let ready = entry.ready {
            Task { await ready.disconnect() }
        }
    }
}
