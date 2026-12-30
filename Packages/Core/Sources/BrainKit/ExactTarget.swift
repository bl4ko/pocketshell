import Foundation
import MonitorKit
import TmuxKit

/// Finds the one agent or session a name means, for actions that are hard to undo. `AgentResolver` and
/// `SessionResolver` guess instead (the current one wins a tie), and a guess once closed a working agent.
enum ExactTarget {
    struct Item {
        var id: String
        var names: Set<String>
        var words: Set<String>

        init(id: String, names: [String?], details: [String?]) {
            self.id = id
            self.names = Set(names.map { AgentResolver.normalize($0 ?? "") }).subtracting([""])
            words = Set((names + details).flatMap { ExactTarget.words($0 ?? "") })
        }

        func has(_ word: String) -> Bool {
            words.contains(word) || (word.count > 2 && Int(word) == nil && words.contains { $0.hasPrefix(word) })
        }
    }

    enum Match: Equatable {
        case found(String)
        /// The items the name could mean. One item means that only a part of the name fits it.
        case unsure([String])
        case none
    }

    static func resolve(_ name: String?, among items: [Item]) -> Match {
        if let exact = items.first(where: { $0.id == name }) { return .found(exact.id) }
        if isID(name) { return .none }
        let said = words(name ?? "")
        let core = said.filter { !places.contains($0) }
        if core.contains(where: { AgentKind(rawValue: $0) == nil }) {
            let keys = Set([said, core].map { $0.joined(separator: " ") })
            let exact = items.filter { !$0.names.isDisjoint(with: keys) }
            if !exact.isEmpty { return match(exact) }
        }
        let counts = items.map { item in core.filter(item.has).count }
        guard let best = counts.max(), best > 0 || core.isEmpty else { return .none }
        let top = zip(items, counts).filter { $0.1 == best }.map(\.0)
        return best == core.count ? match(top) : .unsure(top.map(\.id))
    }

    /// An id that matches nothing must not match by its words: "window:@2" is not the window with the index 2.
    static func isID(_ name: String?) -> Bool {
        name?.wholeMatch(of: /(tab|window|tmux|tmux-session|herdr|herdr-[a-z]+):\S+/) != nil
    }

    static func namesNothing(_ name: String?) -> Bool {
        words(name ?? "").allSatisfy(places.contains)
    }

    private static func match(_ items: [Item]) -> Match {
        items.count == 1 ? .found(items[0].id) : .unsure(items.map(\.id))
    }

    private static func words(_ text: String) -> [String] {
        AgentResolver.normalize(text).split(separator: " ").map(String.init)
    }

    private static let places: Set<String> = [
        "the", "a", "an", "my", "in", "on", "of", "called", "named", "one", "this", "that", "it", "here", "current",
        "agent",
        "tab", "tabs", "window", "pane", "split", "session", "workspace", "terminal", "tmux", "herdr",
    ]
}

extension UserOrder {
    /// "This one" and "the current tab" mean what is on screen. "It" can also mean what was talked about.
    static func meansCurrent(_ turn: String?) -> Bool {
        let said = ConfirmationGate.words(turn ?? "")
        guard said.allSatisfy({ !elsewhere.contains($0) }) else { return false }
        return said.indices.contains { index in
            guard ["this", "current"].contains(said[index]) else { return false }
            return index + 1 == said.count ? said[index] == "this" : pointed.contains(said[index + 1])
        }
    }

    static let elsewhere: Set<String> = [
        "other", "others", "another", "except", "keep", "leave", "not", "never", "don't", "dont", "without",
    ]
    private static let pointed: Set<String> = [
        "one", "tab", "window", "pane", "split", "session", "workspace", "terminal", "shell", "agent", "claude",
        "codex", "please", "now",
    ]
}

extension AgentToolbox {
    /// The answer when `name` does not clearly mean `agent`, else nil. `pool` holds the agents the action is about,
    /// such as the working ones for an interrupt.
    func unsure(_ agent: BrainAgent, _ name: String?, among pool: (BrainAgent) -> Bool = { _ in true }) -> String? {
        if agent.isCurrent, ExactTarget.namesNothing(name), UserOrder.meansCurrent(spokenTurns?.last) { return nil }
        let pool = agents.filter { $0.id == agent.id || pool($0) }
        let ids: [String]
        switch ExactTarget.resolve(name, among: pool.map(\.exactItem)) {
        case .found(agent.id): return nil
        case .found(let id): ids = [id]
        case .unsure(let several): ids = several
        case .none: ids = pool.map(\.id)
        }
        return Self.which(pool.filter { ids.contains($0.id) })
    }

    static func which(_ agents: [BrainAgent]) -> String {
        which(
            agents.map { agent in
                var item: [String: Any] = [
                    "name": agent.spokenName, "id": agent.id, "status": agent.status.rawValue, "where": agent.where_,
                ]
                if agent.isCurrent { item["current"] = true }
                return item
            })
    }

    static func which(_ candidates: [[String: Any]]) -> String {
        let shown = Array(candidates.prefix(8))
        let more = candidates.count > shown.count ? ", and \(candidates.count - shown.count) more" : ""
        return json([
            "error": "Which one? " + shown.compactMap { $0["name"] as? String }.joined(separator: ", ") + more,
            "candidates": shown,
            "instruction":
                "Nothing was done. If the conversation makes clear which one the user means, such as the one "
                + "you just offered, call the tool again with its id. Else ask one short question that names them.",
        ])
    }
}

extension BrainAgent {
    fileprivate var exactItem: ExactTarget.Item {
        let place: [String] =
            switch location {
            case .tmux(let session, let index, _, _): [session, String(index)]
            case .herdr: []
            }
        return ExactTarget.Item(
            id: id, names: [spokenName, name, title],
            details: [kind.rawValue, cwd.map { ($0 as NSString).lastPathComponent }] + place)
    }
}

extension SessionToolbox {
    enum Exact {
        case found(BrainSession)
        case unsure([BrainSession])
        case none
    }

    /// `typing` treats everything that types into the same pane as one target: a key reaches only that pane, but
    /// closing a Herdr tab or a tmux session ends all its panes.
    func exact(_ name: String?, typing: Bool = false, among pool: (BrainSession) -> Bool = { _ in true }) -> Exact {
        let all = sessions
        if let session = all.first(where: { $0.id == name }) { return .found(session) }
        if let agent = agents.first(where: { $0.id == name }), let session = session(for: agent) {
            return .found(session)
        }
        let key = AgentResolver.normalize(name ?? "")
        let spoken = all.filter { AgentResolver.normalize($0.spokenName) == key }
        if !spoken.isEmpty { return spoken.count == 1 ? .found(spoken[0]) : .unsure(spoken) }
        let words = key.split(separator: " ").map(String.init)
        if !ExactTarget.isID(name), let positioned = SessionResolver.positional(words, in: all) {
            return .found(positioned)
        }
        let pointer = ExactTarget.namesNothing(name)
        if pointer, UserOrder.meansCurrent(spokenTurns?.last),
            case .found(let current) = SessionResolver.resolve(name, in: all), current.isCurrent
        {
            return .found(current)
        }
        let known = all.filter(pool)
        let kinds = SessionResolver.statedKinds(words)
        let stated = known.filter { kinds.contains($0.kind) }
        let first = stated.isEmpty ? .none : exact(name, in: stated, typing: typing)
        if case .found = first { return first }
        return pointer && !stated.isEmpty ? first : exact(name, in: known, typing: typing)
    }

    private func exact(_ name: String?, in sessions: [BrainSession], typing: Bool) -> Exact {
        let groups = Dictionary(grouping: sessions) { terminal($0, typing: typing) }.values.map { group in
            group.sorted { SessionResolver.rank($0) < SessionResolver.rank($1) }
        }
        let items = groups.map { group in
            ExactTarget.Item(id: group[0].id, names: group.flatMap(names), details: group.flatMap(details))
        }
        func shown(_ ids: [String]) -> [BrainSession] { sessions.filter { ids.contains($0.id) } }
        switch ExactTarget.resolve(name, among: items) {
        case .found(let id): return shown([id]).first.map(Exact.found) ?? .none
        case .unsure(let ids): return .unsure(shown(ids))
        case .none: return .none
        }
    }

    func terminal(_ session: BrainSession, typing: Bool) -> String {
        let types =
            switch session.place {
            case .tab(_, .tmux), .tmuxWindow, .herdrPane: true
            case .herdrTab(let host, _, let tab): paneCount(host: host, tab: tab) == 1
            case .tab, .tmuxSession, .herdrWorkspace: false
            }
        guard typing || types else { return session.id }
        return switch endpoint(session) {
        case .tmux(let pane): "tmux:\(pane)"
        case .herdr(let host, let pane): "herdr:\(host):\(pane)"
        case .local, nil: session.id
        }
    }

    /// Closing the app tab of a tmux window keeps the window running, so the window needs its own word.
    func endsMoreThanShown(_ session: BrainSession) -> Bool {
        guard case .tmuxWindow = session.place, !isWider(session) else { return isWider(session) }
        let own = terminal(session, typing: false)
        return sessions.contains { $0.kind == .tab && terminal($0, typing: false) == own }
    }

    private func isWider(_ session: BrainSession) -> Bool {
        switch session.place {
        case .tmuxSession, .herdrWorkspace: true
        case .herdrTab(let host, _, let tab): paneCount(host: host, tab: tab) > 1
        case .tmuxWindow(_, _, let id, _): (layout.windows.first { $0.windowID == id }?.panes ?? 1) > 1
        case .tab, .herdrPane: false
        }
    }

    private func paneCount(host: String, tab: String) -> Int {
        layout.snapshot(host)?.panes?.filter { $0.tabID == tab }.count ?? 1
    }

    private func names(_ session: BrainSession) -> [String?] {
        // An app tab that shows Herdr carries the title of the focused pane, but closing it does not close that pane.
        var names: [String?] = [session.name, session.spokenName]
        if case .tab(_, .herdr) = session.place { return names }
        names.append(session.aka)
        if let agent = session.agent { names += [session.name, session.aka].map { $0.map { "\(agent) \($0)" } } }
        return names
    }

    private func details(_ session: BrainSession) -> [String?] {
        let inside = [session.parent, session.number.map(String.init)]
        switch session.place {
        case .tab(_, .herdr), .tmuxSession, .herdrWorkspace: return inside
        case .herdrTab(let host, _, let tab) where paneCount(host: host, tab: tab) > 1: return inside
        case .tab, .tmuxWindow, .herdrTab, .herdrPane:
            let folder = session.cwd.map { ($0 as NSString).lastPathComponent }
            return inside + [folder, session.agent ?? SessionResolver.withoutAgent.joined(separator: " ")]
        }
    }

    func unsure(_ session: BrainSession, _ name: String?, among pool: (BrainSession) -> Bool) -> String? {
        let own = terminal(session, typing: true)
        switch exact(name, typing: true, among: { terminal($0, typing: true) == own || pool($0) }) {
        case .found(let found): return terminal(found, typing: true) == own ? nil : Self.which([found])
        case .unsure(let several): return Self.which(several)
        case .none: return Self.which([session])
        }
    }

    static func which(_ sessions: [BrainSession]) -> String {
        AgentToolbox.which(
            sessions.map { session in
                var item = SessionCatalog.summary(session)
                item["name"] = session.spokenName
                return item
            })
    }

    func workingAgents(in session: BrainSession) -> Int {
        agents.filter { agent in
            guard agent.status == .busy else { return false }
            switch (session.place, agent.location) {
            case (.tmuxSession(let name), .tmux(let own, _, _, _)): return Tmux.baseSessionName(own) == name
            case (.tmuxWindow(_, _, let window, _), .tmux(_, _, let own, _)): return own == window
            case (.herdrWorkspace(let host, let id), .herdr(let own, _, _, let workspace)):
                return own == host && workspace == id
            case (.herdrTab(let host, _, let id), .herdr(let own, _, let tab, _)): return own == host && tab == id
            case (.herdrPane(let host, _, _, let id), .herdr(let own, let pane, _, _)): return own == host && pane == id
            default: return false
            }
        }.count
    }

    func closeQuestion(_ session: BrainSession) -> String {
        if session.kind == .tab { return "Should I close the \(session.spokenName)?" }
        // The question stays last: a quick yes counts only once the whole text was heard.
        return switch workingAgents(in: session) {
        case 0: "Should I close the \(session.spokenName) and stop its programs?"
        case 1: "An agent is working in the \(session.spokenName) right now. Should I close it anyway?"
        case let count: "\(count) agents are working in the \(session.spokenName) right now. Should I close it anyway?"
        }
    }
}
