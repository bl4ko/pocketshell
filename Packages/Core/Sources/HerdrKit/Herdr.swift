import Compression
import Foundation
import Models

public struct HerdrSession: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var isDefault: Bool
    public var running: Bool

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, running
        case isDefault = "default"
    }

    public init(name: String, isDefault: Bool, running: Bool) {
        self.name = name
        self.isDefault = isDefault
        self.running = running
    }
}

public enum HerdrAgentStatus: String, Codable, Equatable, Sendable {
    case idle
    case working
    case blocked
    case done
    case unknown

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .unknown
    }

    public var switcherLabel: String {
        switch self {
        case .working: "busy"
        case .blocked: "needs input"
        case .done: "done"
        case .idle: "idle"
        case .unknown: "unknown"
        }
    }
}

public struct HerdrWorkspace: Codable, Equatable, Sendable, Identifiable {
    public var id: String { workspaceID }
    public var workspaceID: String
    public var number: Int
    public var label: String
    public var status: HerdrAgentStatus
    public var focused: Bool
    public var worktree: Worktree?

    public struct Worktree: Codable, Equatable, Sendable {
        public var isLinked: Bool

        enum CodingKeys: String, CodingKey {
            case isLinked = "is_linked_worktree"
        }
    }

    enum CodingKeys: String, CodingKey {
        case workspaceID = "workspace_id"
        case number, label, focused, worktree
        case status = "agent_status"
    }
}

public struct HerdrAgent: Codable, Equatable, Sendable, Identifiable {
    public var id: String { paneID }
    public var paneID: String
    public var workspaceID: String
    public var tabID: String
    public var agent: String?
    public var name: String?
    public var displayAgent: String?
    public var title: String?
    public var status: HerdrAgentStatus
    public var focused: Bool
    public var terminalTitle: String?
    public var terminalTitleStripped: String?
    public var cwd: String?
    public var foregroundCwd: String?

    enum CodingKeys: String, CodingKey {
        case paneID = "pane_id"
        case workspaceID = "workspace_id"
        case tabID = "tab_id"
        case agent, name, title, focused, cwd
        case displayAgent = "display_agent"
        case status = "agent_status"
        case terminalTitle = "terminal_title"
        case terminalTitleStripped = "terminal_title_stripped"
        case foregroundCwd = "foreground_cwd"
    }

    public var sessionTitle: String? {
        SessionTitle.clean(terminalTitleStripped ?? terminalTitle, cwd: foregroundCwd ?? cwd)
    }
}

public struct HerdrPane: Codable, Equatable, Sendable, Identifiable {
    public var id: String { paneID }
    public var paneID: String
    public var workspaceID: String
    public var tabID: String
    public var agent: String?
    public var label: String?
    public var cwd: String?
    public var foregroundCwd: String?
    public var status: HerdrAgentStatus
    public var focused: Bool
    public var scroll: HerdrScroll? = nil

    enum CodingKeys: String, CodingKey {
        case paneID = "pane_id"
        case workspaceID = "workspace_id"
        case tabID = "tab_id"
        case agent, label, cwd, focused, scroll
        case foregroundCwd = "foreground_cwd"
        case status = "agent_status"
    }
}

public struct HerdrScroll: Codable, Equatable, Sendable {
    public var offsetFromBottom: Int
    public var maxOffsetFromBottom: Int
    public var viewportRows: Int?

    public init(offsetFromBottom: Int, maxOffsetFromBottom: Int, viewportRows: Int? = nil) {
        self.offsetFromBottom = offsetFromBottom
        self.maxOffsetFromBottom = maxOffsetFromBottom
        self.viewportRows = viewportRows
    }

    enum CodingKeys: String, CodingKey {
        case offsetFromBottom = "offset_from_bottom"
        case maxOffsetFromBottom = "max_offset_from_bottom"
        case viewportRows = "viewport_rows"
    }

    // The client sends whole wheel events with a UInt16 line count. Verify the resulting row even for partial pages.
    public func wheels(to offset: Int, linesPerWheel: Int) -> (up: Bool, count: Int, offset: Int)? {
        let current = offsetFromBottom
        let top = maxOffsetFromBottom
        guard current >= 0, current <= top, offset >= 0, offset <= top, offset != current else { return nil }
        let step = Int(UInt16(clamping: max(1, linesPerWheel)))
        let count = 1 + (abs(offset - current) - 1) / step
        guard count <= 2000 else { return nil }
        let lines = count * step
        let up = offset > current
        return (up, count, up ? current + min(top - current, lines) : max(0, current - lines))
    }
}

public struct HerdrLayout: Codable, Equatable, Sendable {
    public struct Rect: Codable, Equatable, Sendable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
    }

    public struct Pane: Codable, Equatable, Sendable {
        public var paneID: String
        public var rect: Rect?

        enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
            case rect
        }
    }

    public var tabID: String
    public var focusedPaneID: String?
    public var zoomed: Bool
    public var panes: [Pane]
    public var area: Rect?

    public func side(of paneID: String) -> String? {
        guard panes.count == 2, !zoomed,
            let here = panes.first(where: { $0.paneID == paneID })?.rect,
            let other = panes.first(where: { $0.paneID != paneID })?.rect
        else { return nil }
        if here.y == other.y, here.x != other.x { return here.x < other.x ? "left" : "right" }
        if here.x == other.x, here.y != other.y { return here.y < other.y ? "top" : "bottom" }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case tabID = "tab_id"
        case focusedPaneID = "focused_pane_id"
        case zoomed, panes, area
    }
}

public struct HerdrTab: Codable, Equatable, Sendable, Identifiable {
    public var id: String { tabID }
    public var tabID: String
    public var workspaceID: String
    public var label: String
    public var number: Int?
    public var status: HerdrAgentStatus?
    public var paneCount: Int?

    enum CodingKeys: String, CodingKey {
        case tabID = "tab_id"
        case workspaceID = "workspace_id"
        case label, number
        case status = "agent_status"
        case paneCount = "pane_count"
    }

    public init(
        tabID: String, workspaceID: String, label: String, number: Int? = nil, status: HerdrAgentStatus? = nil,
        paneCount: Int? = nil
    ) {
        self.tabID = tabID
        self.workspaceID = workspaceID
        self.label = label
        self.number = number
        self.status = status
        self.paneCount = paneCount
    }
}

public struct HerdrSnapshot: Codable, Equatable, Sendable {
    public var version: String
    public var protocolVersion: Int
    public var focusedWorkspaceID: String?
    public var focusedTabID: String?
    public var focusedPaneID: String?
    public var workspaces: [HerdrWorkspace]
    public var agents: [HerdrAgent]
    public var tabs: [HerdrTab]?
    public var panes: [HerdrPane]?
    public var layouts: [HerdrLayout]?

    enum CodingKeys: String, CodingKey {
        case version, workspaces, agents, tabs, panes, layouts
        case protocolVersion = "protocol"
        case focusedWorkspaceID = "focused_workspace_id"
        case focusedTabID = "focused_tab_id"
        case focusedPaneID = "focused_pane_id"
    }
}

public enum HerdrServer: Hashable, Sendable, ExpressibleByStringLiteral {
    case local(String)
    case machine(HerdrMachine)

    public init(stringLiteral session: String) {
        self = .local(session)
    }

    public var key: String {
        switch self {
        case .local(let session): session
        case .machine(let machine): "machine:\(machine.id)"
        }
    }

    public var machine: HerdrMachine? {
        if case .machine(let machine) = self { return machine }
        return nil
    }

    public var localSession: String? {
        if case .local(let session) = self { return session }
        return nil
    }
}

extension TabRecord {
    public var herdrServer: HerdrServer? {
        guard let session = herdrSession else { return nil }
        return herdrMachine.map(HerdrServer.machine) ?? .local(session)
    }
}

public enum HerdrCompatibility: Equatable, Sendable {
    case compatible
    case liveHandoff(command: String)
    case clientUpdateRequired(serverVersion: String)
    case restartRequired(command: String)
}

public enum Herdr {
    static let executable = "PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH:$HOME/.local/bin\" herdr"

    public static func listSessionsCommand() -> String {
        "\(executable) session list --json"
    }

    public enum DeltaSnapshot: Equatable, Sendable {
        case unchanged
        case updated(HerdrSnapshot, hash: String?)
    }

    public static func snapshotCommand(session: HerdrServer) -> String {
        "\(commandPrefix(session: session)) api snapshot"
    }

    public static func deltaSnapshotCommand(session: HerdrServer, lastHash: String?) -> String {
        let cmd = snapshotCommand(session: session)
        let expected = lastHash.map(shellQuote) ?? "''"
        return
            "o=$(\(cmd)) || exit $?; "
            + "h=$(printf '%s' \"$o\" | cksum | awk '{print $1\"-\"$2}'); "
            + "if [ -n \(expected) ] && [ \"$h\" = \(expected) ]; then printf '@@same@@\\n'; "
            + "elif command -v gzip >/dev/null 2>&1 && command -v base64 >/dev/null 2>&1; then "
            + "printf '@@hash:%s@@\\n@@gz@@\\n' \"$h\"; printf '%s' \"$o\" | gzip -1 | base64; "
            + "else printf '@@hash:%s@@\\n%s\\n' \"$h\" \"$o\"; fi"
    }

    public static func attachCommand(session: HerdrServer) -> String {
        switch session {
        case .local: return commandPrefix(session: session)
        case .machine(let machine):
            let remote = "\(executable) --remote \(shellQuote(machine.target))"
            return machine.session == "default" ? remote : "\(remote) --session \(shellQuote(machine.session))"
        }
    }

    public static func listMachinesCommand() -> String {
        "\(executable) machine list --json"
    }

    public static func parseMachines(_ output: String) -> [HerdrMachine] {
        (decode([HerdrMachine].self, from: output) ?? []).filter(\.enabled)
    }

    public static func clientStatusCommand(session: HerdrServer) -> String {
        "\(commandPrefix(session: session)) status client --json"
    }

    public static func serverStatusCommand(session: HerdrServer) -> String {
        "\(commandPrefix(session: session)) status server --json"
    }

    public static func updateCommand() -> String {
        "\(executable) update"
    }

    public static func compatibility(clientOutput: String, serverOutput: String, session: String) -> HerdrCompatibility
    {
        guard let client = decode(ClientStatus.self, from: clientOutput),
            let server = decode(ServerStatus.self, from: serverOutput), server.running,
            let serverProtocol = server.protocolVersion, serverProtocol != client.protocolVersion
        else { return .compatible }
        guard serverProtocol < client.protocolVersion else {
            return .clientUpdateRequired(serverVersion: server.version ?? "newer")
        }
        guard server.capabilities?.liveHandoff == true else {
            return .restartRequired(command: restartCommand(session: session))
        }
        return .liveHandoff(
            command:
                "\(commandPrefix(session: .local(session))) server live-handoff --import-exe \(shellQuote(client.binary)) --expected-protocol \(client.protocolVersion) --expected-version \(shellQuote(client.version))"
        )
    }

    public static func focusWorkspaceCommand(session: HerdrServer, workspaceID: String) -> String {
        "\(commandPrefix(session: session)) workspace focus \(shellQuote(workspaceID))"
    }

    public static func focusTabCommand(session: HerdrServer, tabID: String) -> String {
        "\(commandPrefix(session: session)) tab focus \(shellQuote(tabID))"
    }

    public static func focusAgentCommand(session: HerdrServer, paneID: String, tabID: String) -> String {
        "\(commandPrefix(session: session)) agent focus \(shellQuote(paneID)) || \(focusTabCommand(session: session, tabID: tabID))"
    }

    public static func paneShellPIDCommand(session: HerdrServer, paneID: String) -> String {
        "\(commandPrefix(session: session)) pane process-info --pane \(shellQuote(paneID))"
            + " | sed -n 's/.*\"shell_pid\":\\([0-9][0-9]*\\).*/\\1/p'"
    }

    public static func paneReadCommand(session: HerdrServer, paneID: String, ansi: Bool = true) -> String {
        "\(commandPrefix(session: session)) pane read \(shellQuote(paneID)) --source visible"
            + (ansi ? " --format ansi" : "")
    }

    public static func scrollSocketProbe(session: HerdrServer) -> String? {
        // A saved machine's socket path can name a different server on the SSH host.
        guard session.machine == nil else { return nil }
        return "command -v nc >/dev/null && " + serverStatusCommand(session: session)
    }

    public static func scrollCommand(serverStatus: String, paneID: String, offset: Int) -> String? {
        guard let status = decode(ServerStatus.self, from: serverStatus), status.running,
            let socket = status.socket, socket.hasPrefix("/"), !socket.contains("\0"), offset >= 0
        else { return nil }
        let request: [String: Any] = [
            "id": "pocketshell", "method": "pane.scroll",
            "params": ["pane_id": paneID, "offset_from_bottom": offset],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys]) else {
            return nil
        }
        let message = shellQuote(String(decoding: data, as: UTF8.self))
        return "printf '%s\\n' \(message) | nc -w 2 -U \(shellQuote(socket))"
    }

    public static func nextAgentNeedingInput(in snapshot: HerdrSnapshot) -> HerdrAgent? {
        let workspaceRank = Dictionary(
            snapshot.workspaces.map { ($0.workspaceID, $0.number) }, uniquingKeysWith: { first, _ in first })
        let tabRank = Dictionary(
            (snapshot.tabs ?? []).enumerated().map { ($0.element.tabID, $0.offset) },
            uniquingKeysWith: { first, _ in first })
        func rank(_ item: EnumeratedSequence<[HerdrAgent]>.Element) -> (Int, Int, Int) {
            (workspaceRank[item.element.workspaceID] ?? .max, tabRank[item.element.tabID] ?? .max, item.offset)
        }
        let ordered = snapshot.agents.enumerated().sorted { rank($0) < rank($1) }.map(\.element)
        let start = ordered.firstIndex(where: \.focused).map { $0 + 1 } ?? 0
        return (ordered[start...] + ordered[..<start]).first { $0.status == .blocked }
    }

    public static func tab(matching spoken: String, in tabs: [HerdrTab]) -> HerdrTab? {
        let key = matchKey(spoken)
        guard !key.isEmpty else { return nil }
        let keyed = tabs.map { (tab: $0, key: matchKey($0.label)) }
        if let exact = keyed.first(where: { $0.key == key }) { return exact.tab }
        guard key.count >= 3 else { return nil }
        if let part = keyed.filter({ $0.key.contains(key) }).min(by: { $0.key.count < $1.key.count }) {
            return part.tab
        }
        return
            keyed
            .map { (tab: $0.tab, distance: editDistance($0.key, key), limit: max(1, $0.key.count / 4)) }
            .filter { $0.distance <= $0.limit }
            .min { $0.distance < $1.distance }?.tab
    }

    public static func parseSessions(_ output: String) -> [HerdrSession] {
        (try? decodeSessions(output)) ?? []
    }

    public static func decodeSessions(_ output: String) throws -> [HerdrSession] {
        try JSONDecoder().decode(SessionEnvelope.self, from: Data(output.utf8)).sessions
    }

    public static func parseSnapshot(_ output: String) -> HerdrSnapshot? {
        guard let data = output.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SnapshotEnvelope.self, from: data).result.snapshot
    }

    public static func parseDeltaSnapshot(_ output: String) -> DeltaSnapshot? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "@@same@@" { return .unchanged }
        if output.hasPrefix("@@hash:"), let firstNewline = output.firstIndex(of: "\n") {
            let header = output[..<firstNewline]
            guard header.hasSuffix("@@") else { return nil }
            let hash = String(header.dropFirst(7).dropLast(2))
            let rest = output[output.index(after: firstNewline)...]
            if rest.hasPrefix("@@gz@@\n") {
                let encoded = String(rest.dropFirst(7))
                guard let compressed = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                    let plain = gunzip(compressed),
                    let snapshot = try? JSONDecoder().decode(SnapshotEnvelope.self, from: plain).result.snapshot
                else { return nil }
                return .updated(snapshot, hash: hash.isEmpty ? nil : hash)
            }
            guard let snapshot = parseSnapshot(String(rest)) else { return nil }
            return .updated(snapshot, hash: hash.isEmpty ? nil : hash)
        }
        guard let snapshot = parseSnapshot(output) else { return nil }
        return .updated(snapshot, hash: nil)
    }

    static func gunzip(_ data: Data) -> Data? {
        guard data.count >= 18, data[data.startIndex] == 0x1f, data[data.startIndex + 1] == 0x8b,
            data[data.startIndex + 2] == 0x08
        else { return nil }
        let trailerStart = data.endIndex - 8
        let flags = data[data.startIndex + 3]
        var offset = data.startIndex + 10
        if (flags & 0x04) != 0 {
            guard offset + 2 <= trailerStart else { return nil }
            let extraLen = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + extraLen
            guard offset <= trailerStart else { return nil }
        }
        if (flags & 0x08) != 0 {
            guard offset < trailerStart, let zero = data[offset..<trailerStart].firstIndex(of: 0) else { return nil }
            offset = zero + 1
        }
        if (flags & 0x10) != 0 {
            guard offset < trailerStart, let zero = data[offset..<trailerStart].firstIndex(of: 0) else { return nil }
            offset = zero + 1
        }
        if (flags & 0x02) != 0 {
            guard offset + 2 <= trailerStart else { return nil }
            offset += 2
        }
        guard offset < trailerStart else { return nil }
        let deflated = data[offset..<trailerStart]
        let expectedSize =
            Int(data[data.endIndex - 4])
            | (Int(data[data.endIndex - 3]) << 8)
            | (Int(data[data.endIndex - 2]) << 16)
            | (Int(data[data.endIndex - 1]) << 24)
        var capacity = max(expectedSize, deflated.count * 4, 4096)
        let maxCapacity = 16 * 1024 * 1024
        return deflated.withUnsafeBytes { raw -> Data? in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            while capacity <= maxCapacity {
                var out = Data(count: capacity)
                let decoded = out.withUnsafeMutableBytes { dst -> Int in
                    guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstBase, capacity, src, deflated.count, nil, COMPRESSION_ZLIB)
                }
                if decoded == 0 { return nil }
                if decoded < capacity {
                    out.count = decoded
                    return out
                }
                capacity *= 2
            }
            return nil
        }
    }

    public static func commandPrefix(session: HerdrServer) -> String {
        switch session {
        case .local(let name): name == "default" ? executable : "\(executable) --session \(shellQuote(name))"
        case .machine(let machine): "\(executable) --machine \(shellQuote(machine.id))"
        }
    }

    static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func matchKey(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let b = Array(b)
        var row = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var next = [i + 1]
            for (j, cb) in b.enumerated() {
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (ca == cb ? 0 : 1)))
            }
            row = next
        }
        return row[b.count]
    }

    private static func restartCommand(session: String) -> String {
        session == "default" ? "herdr server stop" : "herdr session stop \(shellQuote(session))"
    }

    static func decode<T: Decodable>(_ type: T.Type, from output: String) -> T? {
        guard let data = output.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

private struct ClientStatus: Decodable {
    var version: String
    var protocolVersion: Int
    var binary: String

    enum CodingKeys: String, CodingKey {
        case version, binary
        case protocolVersion = "protocol"
    }
}

private struct ServerStatus: Decodable {
    struct Capabilities: Decodable {
        var liveHandoff: Bool

        enum CodingKeys: String, CodingKey {
            case liveHandoff = "live_handoff"
        }
    }

    var running: Bool
    var socket: String?
    var version: String?
    var protocolVersion: Int?
    var capabilities: Capabilities?

    enum CodingKeys: String, CodingKey {
        case running, version, capabilities, socket
        case protocolVersion = "protocol"
    }

}

private struct SessionEnvelope: Codable {
    var sessions: [HerdrSession]
}

private struct SnapshotEnvelope: Codable {
    struct Result: Codable {
        var snapshot: HerdrSnapshot
    }

    var result: Result
}
