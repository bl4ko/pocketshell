import Foundation
import HerdrKit
import Models
import MonitorKit

/// An open agent that voice mode can read but not drive: it runs on one of Herdr's saved machines, or it is a program
/// other than Claude and Codex.
public struct OtherAgent: Equatable, Sendable, Identifiable {
    var kind: String
    var label: String
    var machine: String?
    var server: HerdrServer
    var paneID: String
    var status: BrainAgent.Status

    public var id: String { "\(server.key):\(paneID)" }

    public var spokenName: String { label.isEmpty ? kind : "\(kind) \(label)" }

    var place: String { machine.map { "on \($0)" } ?? "on this host" }

    static func list(_ snapshot: HerdrSnapshot, server: HerdrServer, skipping driven: Bool) -> [OtherAgent] {
        let tabs = Dictionary((snapshot.tabs ?? []).map { ($0.tabID, $0) }, uniquingKeysWith: { first, _ in first })
        return snapshot.agents.compactMap { agent in
            guard let program = [agent.agent, agent.displayAgent].compactMap({ $0 }).first(where: { !$0.isEmpty })
            else { return nil }
            let known = AgentKind(rawValue: program.lowercased())
            if driven, known != nil { return nil }
            let tab = tabs[agent.tabID]?.label
            let names = [agent.sessionTitle, agent.name, tab.flatMap { Int($0) == nil ? $0 : nil }]
            return OtherAgent(
                kind: known?.displayName ?? program.prefix(1).uppercased() + program.dropFirst(),
                label: names.compactMap { $0 }.first { !$0.isEmpty } ?? "", machine: server.machine?.label,
                server: server, paneID: agent.paneID, status: BrainAgent.Status(agent.status))
        }
    }

    func hasSameName(as other: OtherAgent) -> Bool {
        id == other.id && kind == other.kind && label == other.label
    }

    var readCommand: String {
        "\(Herdr.commandPrefix(session: server)) pane read \(HostAgents.shellQuote(paneID)) "
            + "--source recent-unwrapped --lines 200"
    }

    static func text(ofScreen output: String) -> String {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            String(line.filter { !"─━═│┃╭╮╰╯┌┐└┘├┤▔▁".contains($0) }).trimmingCharacters(in: .whitespaces)
        }
        return String(lines.filter { !$0.isEmpty }.joined(separator: "\n").suffix(6000))
    }

    func score(_ key: String, countsMachine: Bool = false) -> Int {
        var score = AgentResolver.score(
            key, spoken: spokenName, name: "", title: label, folder: "", kind: kind.lowercased())
        let kinds = OtherAgents.kindWords.intersection(OtherAgents.words(key))
        if countsMachine, score < AgentResolver.exact, let machine, OtherAgents.mentions(machine, in: key),
            kinds.isEmpty || kinds.contains(kind.lowercased())
        {
            score += 50
        }
        return score
    }
}

public struct OtherAgents: Equatable, Sendable {
    public var agents: [OtherAgent] = []
    public var unreachable: [String] = []
    /// Labels of all saved machines, also of those that do not answer.
    var machines: [String] = []
    /// Agents under names that are no longer in the list: closed, renamed, or on a machine that went silent.
    var former: [OtherAgent] = []
    var isLoaded = true

    var isEmpty: Bool { agents.isEmpty && unreachable.isEmpty }

    enum Match: Equatable {
        case none
        case found(OtherAgent)
        case ambiguous([String])
        /// The name means an agent on another machine that is not in the list. It must not fall back to one here.
        case elsewhere(String)
    }

    static let kindWords = Set([AgentKind.claude, .codex].map(\.rawValue))
    static let fillers: Set<String> = [
        "the", "a", "my", "one", "agent", "session", "thread", "in", "on", "of", "at", "this", "that", "current",
        "here",
        "host", "local", "tab", "window", "pane", "code", "idle", "busy", "waiting", "done",
    ]

    static func words(_ key: String) -> Set<String> { Set(key.split(separator: " ").map(String.init)) }

    static func mentions(_ label: String, in key: String) -> Bool {
        let label = AgentResolver.normalize(label)
        return !label.isEmpty && " \(key) ".contains(" \(label) ")
    }

    /// The other agent that `name` means, when it fits better than every agent the app can drive.
    func resolve(_ name: String?, against driven: [BrainAgent]) -> Match {
        if let exact = agents.first(where: { $0.id == name }) { return .found(exact) }
        let key = AgentResolver.normalize(name ?? "")
        guard !key.isEmpty, !AgentResolver.currentNames.contains(key), !driven.contains(where: { $0.id == name })
        else { return .none }
        let words = Self.words(key)
        let kinds = words.intersection(Self.kindWords)
        let known = driven.reduce(into: Self.fillers.union(Self.kindWords)) {
            $0.formUnion(Self.words(AgentResolver.normalize($1.where_)))
        }
        let named = machines.filter { Self.mentions($0, in: key) }
        let isBare = named.isEmpty && words.subtracting(known).isEmpty
        if isBare, driven.contains(where: { kinds.contains($0.kind.rawValue) }) { return .none }

        var near = driven.map { (agent: $0, score: AgentResolver.score(key, $0)) }
        var nearest = near.map(\.score).max() ?? 0
        var candidates = agents
        // A named machine rules out this host, however well an agent here fits, unless the name is that agent's own.
        let isElsewhere =
            !named.isEmpty
            && (nearest == 0
                || !near.allSatisfy {
                    $0.score < nearest || $0.score == AgentResolver.exact || Self.owns($0.agent, words, labels: named)
                })
        if isElsewhere {
            near = []
            nearest = 0
            candidates = agents.filter { $0.machine.map(named.contains) == true }
        }
        let scored = candidates.map { (agent: $0, score: $0.score(key, countsMachine: isElsewhere)) }
        let best = scored.map(\.score).max() ?? 0
        let past = former.map { (agent: $0, score: $0.score(key)) }.max { $0.score < $1.score }
        if let past, past.score >= 45, past.score > max(best, nearest) {
            if let renamed = agents.first(where: { $0.id == past.agent.id }) { return .found(renamed) }
            return .elsewhere("\(past.agent.spokenName) was \(past.agent.place) and is not in the list now.")
        }
        if best > 0, best > nearest || (best == nearest && best >= 40) {
            let top = scored.filter { $0.score == best }.map(\.agent)
            if best > nearest, top.count == 1 { return .found(top[0]) }
            return .ambiguous(
                near.filter { $0.score == best }.map { "\($0.agent.spokenName) on this host" } + Self.options(top))
        }
        if isElsewhere, let machine = named.first {
            return .elsewhere(
                unreachable.contains(machine) ? "\(machine) does not answer." : "No agent on \(machine) has that name.")
        }
        // A kind word alone must not pick an agent here while the name may belong to a machine that is not listed.
        if !isBare, nearest <= 20, !isLoaded || !unreachable.isEmpty {
            let missing = isLoaded ? unreachable.joined(separator: " and ") + " does not answer" : "still loading"
            return .elsewhere("No agent here has that name, and the list is not complete: \(missing).")
        }
        return .none
    }

    /// Whether all of `words` are in one of the agent's own name, title, or folder, and not only a machine label.
    private static func owns(_ agent: BrainAgent, _ words: Set<String>, labels: [String]) -> Bool {
        let asked = words.subtracting(fillers).subtracting(kindWords)
        guard !asked.isSubset(of: Self.words(AgentResolver.normalize(labels.joined(separator: " ")))) else {
            return false
        }
        return [agent.name, agent.title, agent.cwd.map { ($0 as NSString).lastPathComponent }].contains {
            asked.isSubset(of: Self.words(AgentResolver.normalize($0 ?? "")))
        }
    }

    private static func options(_ agents: [OtherAgent]) -> [String] {
        let names = agents.map { "\($0.spokenName) \($0.place)" }
        return zip(agents, names).map { agent, name in
            names.filter { $0 == name }.count == 1 ? name : "\(name) (\(agent.status.note), id \(agent.id))"
        }
    }

    /// Whether `name` is the full name of such an agent, or names a machine.
    func names(_ name: String) -> Bool {
        let key = AgentResolver.normalize(name)
        return (agents + former).contains { $0.id == name || $0.score(key) == AgentResolver.exact }
            || machines.contains { Self.mentions($0, in: key) }
    }

    static let notePrefix = "[app: Other open agents, you can read them but not act on them: "

    var note: String? {
        guard !isEmpty else { return nil }
        let places = groups.map { place, agents in
            "\(place): " + agents.map { "\($0.spokenName) (\($0.status.note))" }.joined(separator: "; ")
        }
        let silent = unreachable.map { "\($0) does not answer, its agents are unknown" }
        return Self.notePrefix + (places + silent).joined(separator: ". ") + ".]"
    }

    var groups: [(place: String, agents: [OtherAgent])] {
        var order: [String] = []
        for agent in agents where !order.contains(agent.place) { order.append(agent.place) }
        return order.map { place in (place, agents.filter { $0.place == place }) }
    }
}

extension BrainAgent.Status {
    init(_ status: HerdrAgentStatus) {
        self =
            switch status {
            case .working: .busy
            case .blocked: .waiting
            case .done: .done
            case .idle: .idle
            case .unknown: .unknown
            }
    }

    /// Herdr keeps a finished agent `done` until the user has looked at it.
    var note: String { self == .done ? "done, not looked at yet" : rawValue }
}

/// Keeps the agents of Herdr's saved machines. It loads beside the 5 s poll: a machine that is off must not delay it.
@MainActor
final class MachineAgents {
    static let pollsBetweenLoads = 4
    static let pollsAfterSilence = 12
    // UI tests must not see the developer's machines, see `PSH_HERDR_ONLY` in `HostAgents.listScript`. A host without
    // Herdr (127) has no machines. A Herdr that does not know the command answers `failed` every time.
    static let machinesCommand =
        "[ -n \"${PSH_HERDR_ONLY:-}\" ] || \(Herdr.listMachinesCommand()) "
        + "|| [ $? -eq 127 ] || echo failed"

    private(set) var agents = OtherAgents(isLoaded: false)
    private(set) var isLoading = false
    private let exec: @Sendable (String) async -> String?
    private var loaded: HerdrFleet.Others?
    private var hashes: [String: String] = [:]
    private var pollsLeft = 0
    private var failures = 0
    private var seen: [OtherAgent] = []

    init(exec: @escaping @Sendable (String) async -> String?) { self.exec = exec }

    func poll() {
        pollsLeft -= 1
        if pollsLeft <= 0 { load() }
    }

    func load() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            pollsLeft = Self.pollsBetweenLoads
            guard let output = await exec(Self.machinesCommand) else { return }
            if output.hasSuffix("failed\n") {
                failures += 1
                pollsLeft = 1
                if agents.isLoaded || failures < 2 { return }
            }
            let here = HerdrServer.local("default")
            let (others, hashes) = await HerdrFleet.loadOthersDelta(
                local: here, current: here, cachedMachines: Herdr.parseMachines(output), previous: loaded,
                hashes: hashes, exec: exec)
            loaded = others
            self.hashes = hashes
            var result = OtherAgents(machines: others.machines.map(\.label))
            for machine in others.machines {
                let server = HerdrServer.machine(machine)
                if let snapshot = others.snapshots[server.key] {
                    result.agents += OtherAgent.list(snapshot, server: server, skipping: false)
                } else {
                    result.unreachable.append(machine.label)
                }
            }
            if !result.unreachable.isEmpty { pollsLeft = Self.pollsAfterSilence }
            seen = (seen.filter { old in !result.agents.contains { $0.hasSameName(as: old) } } + result.agents)
                .suffix(300)
            result.former = seen.filter { old in !result.agents.contains { $0.hasSameName(as: old) } }
            agents = result
        }
    }
}
