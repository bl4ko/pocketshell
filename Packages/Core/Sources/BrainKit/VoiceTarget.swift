import Foundation

extension SessionToolbox {
    func splitCloseQuestion(for agent: BrainAgent) -> String? {
        guard let session = session(for: agent) else { return nil }
        return splitCloseQuestion(for: session)
    }

    func splitCloseQuestion(for target: BrainSession) -> String? {
        guard case .herdrPane(let host, _, let tab, _) = target.place, let side = target.paneSide,
            let turn = spokenTurns?.last
        else { return nil }
        let all = sessions
        let panes = all.filter {
            if case .herdrPane(host, _, tab, _) = $0.place { return true }
            return false
        }
        let words = PromptFidelity.content(turn)
        let said = words.lastIndex(where: UserOrder.Verb.close.words.contains).map { words[($0 + 1)...] } ?? words[...]
        let positions = Set(panes.compactMap(\.paneSide))
        var sides = positions.intersection(said)
        if said.isEmpty, !UserOrder.meansCurrent(turn), let prior = spokenTurns?.dropLast().last {
            let phrase = " " + AgentResolver.normalize(prior) + " "
            sides = positions.filter { phrase.contains(" on the \($0) ") || phrase.contains(" \($0) pane ") }
        }
        if sides == [side], SessionResolver.positional([side, "pane"], in: all)?.id == target.id { return nil }
        if sides.isEmpty {
            if target.isCurrent, UserOrder.meansCurrent(turn) { return nil }
            if !said.isEmpty, case .found(let named) = exact(said.joined(separator: " ")), named.id == target.id {
                return nil
            }
        }
        let choices = panes.map { "\($0.spokenName) (\($0.status?.rawValue ?? "shell"))" }
        return "Which pane should close? " + choices.joined(separator: ", ") + ". Ask before trying again."
    }
}

extension AgentResolver {
    static func sharedProjectQuestion(
        for target: BrainAgent, in agents: [BrainAgent], turn: String, message: String
    ) -> String? {
        func project(_ agent: BrainAgent) -> String {
            normalize(agent.cwd.map { ($0 as NSString).lastPathComponent } ?? "").replacingOccurrences(
                of: " ", with: "")
        }
        let folder = project(target)
        guard !folder.isEmpty else { return nil }
        let matches = agents.filter { project($0) == folder }
        guard matches.count > 1 else { return nil }
        let words = PromptFidelity.words(turn)
        guard words.contains(folder) || zip(words, words.dropFirst()).contains(where: { $0 + $1 == folder })
        else { return nil }
        let said = " " + normalize(turn) + " "
        let body = " " + normalize(message) + " "
        func addresses(_ name: String) -> Bool {
            said.contains(" \(name) ") && !body.contains(" \(name) ")
        }
        func names(_ agent: BrainAgent) -> Set<String> {
            Set([agent.kind.rawValue, normalize(agent.title ?? agent.name)]).filter {
                !$0.isEmpty && $0.replacingOccurrences(of: " ", with: "") != folder
            }
        }
        let own = names(target)
        let rivals = matches.filter { $0.id != target.id }.reduce(into: Set<String>()) { $0.formUnion(names($1)) }
        if own.subtracting(rivals).contains(where: addresses), !rivals.subtracting(own).contains(where: addresses) {
            return nil
        }
        return "Which session? " + matches.map(\.spokenName).joined(separator: ", ") + ". Ask before sending."
    }
}
