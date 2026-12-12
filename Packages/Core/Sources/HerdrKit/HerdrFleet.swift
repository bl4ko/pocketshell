import Foundation
import Models

public struct HerdrFleet: Equatable, Sendable {
    public struct Member: Equatable, Sendable, Identifiable {
        public var server: HerdrServer
        public var title: String
        public var isCurrent: Bool
        public var snapshot: HerdrSnapshot?
        public var outline: HerdrOutline?
        public var unreachable: Bool

        public var id: String { server.key }

        public func rowID(_ itemID: String) -> String { "\(server.key)|\(itemID)" }
    }

    public struct Pending: Equatable, Sendable, Identifiable {
        public var member: Member
        public var pane: HerdrOutline.Pane

        public var id: String { member.rowID(pane.paneID) }
    }

    public struct Others: Equatable, Sendable {
        public var machines: [HerdrMachine]
        public var snapshots: [String: HerdrSnapshot]
        public var unreachable: Set<String>

        public init(machines: [HerdrMachine], snapshots: [String: HerdrSnapshot], unreachable: Set<String>) {
            self.machines = machines
            self.snapshots = snapshots
            self.unreachable = unreachable
        }
    }

    public var members: [Member]

    public init(
        hostName: String, local: HerdrServer, current: HerdrServer, currentSnapshot: HerdrSnapshot?, others: Others?
    ) {
        var servers = [local] + (others?.machines ?? []).map(HerdrServer.machine)
        if !servers.contains(where: { $0.key == current.key }) { servers.append(current) }
        members = servers.map { server in
            let isCurrent = server.key == current.key
            let snapshot = isCurrent ? currentSnapshot : others?.snapshots[server.key]
            return Member(
                server: server, title: server.machine?.label ?? hostName, isCurrent: isCurrent, snapshot: snapshot,
                outline: snapshot.map(HerdrOutline.init),
                unreachable: !isCurrent && snapshot == nil && others?.unreachable.contains(server.key) == true)
        }
    }

    public var current: Member? { members.first(where: \.isCurrent) }

    public var needingInput: [Pending] {
        members.flatMap { member in
            (member.outline?.needingInput ?? []).map { Pending(member: member, pane: $0) }
        }
    }

    public var isEmpty: Bool {
        members.allSatisfy { $0.outline?.workspaces.isEmpty ?? true }
    }

    public func shown(showShells: Bool, query: String) -> HerdrFleet {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = self
        result.members = members.compactMap { member in
            var kept = member
            kept.outline = member.outline.map { outline in
                let visible = showShells ? outline : outline.agentsOnly()
                return query.isEmpty || member.title.localizedStandardContains(query)
                    ? visible : visible.filtered(by: query)
            }
            guard !query.isEmpty else { return kept }
            return kept.outline?.workspaces.isEmpty == false ? kept : nil
        }
        return result
    }

    public static func loadOthersDelta(
        local: HerdrServer,
        current: HerdrServer,
        cachedMachines: [HerdrMachine]?,
        previous: Others?,
        hashes: [String: String],
        exec: @escaping @Sendable (String) async -> String?
    ) async -> (others: Others, hashes: [String: String]) {
        let machines: [HerdrMachine]
        if let cachedMachines {
            machines = cachedMachines
        } else {
            machines = Herdr.parseMachines(await exec(Herdr.listMachinesCommand()) ?? "")
        }
        let servers = ([local] + machines.map(HerdrServer.machine)).filter { $0.key != current.key }
        var snapshots: [String: HerdrSnapshot] = [:]
        var nextHashes: [String: String] = [:]
        var unreachable: Set<String> = []
        await withTaskGroup(of: (String, Herdr.DeltaSnapshot?).self) { group in
            for server in servers {
                let lastHash = previous?.snapshots[server.key] != nil ? hashes[server.key] : nil
                group.addTask {
                    let output = await exec(Herdr.deltaSnapshotCommand(session: server, lastHash: lastHash))
                    return (server.key, output.flatMap(Herdr.parseDeltaSnapshot))
                }
            }
            for await (key, delta) in group {
                switch delta {
                case .unchanged:
                    if let cached = previous?.snapshots[key] {
                        snapshots[key] = cached
                        if let hash = hashes[key] { nextHashes[key] = hash }
                    } else {
                        unreachable.insert(key)
                    }
                case .updated(let snapshot, let hash):
                    snapshots[key] = snapshot
                    if let hash { nextHashes[key] = hash }
                case nil:
                    unreachable.insert(key)
                }
            }
        }
        return (Others(machines: machines, snapshots: snapshots, unreachable: unreachable), nextHashes)
    }

    public static func loadOthers(
        local: HerdrServer, current: HerdrServer, exec: @escaping @Sendable (String) async -> String?
    ) async -> Others {
        let machines = Herdr.parseMachines(await exec(Herdr.listMachinesCommand()) ?? "")
        let servers = ([local] + machines.map(HerdrServer.machine)).filter { $0.key != current.key }
        var snapshots: [String: HerdrSnapshot] = [:]
        var unreachable: Set<String> = []
        await withTaskGroup(of: (String, HerdrSnapshot?).self) { group in
            for server in servers {
                group.addTask {
                    (server.key, await exec(Herdr.snapshotCommand(session: server)).flatMap(Herdr.parseSnapshot))
                }
            }
            for await (key, snapshot) in group {
                if let snapshot {
                    snapshots[key] = snapshot
                } else {
                    unreachable.insert(key)
                }
            }
        }
        return Others(machines: machines, snapshots: snapshots, unreachable: unreachable)
    }
}
