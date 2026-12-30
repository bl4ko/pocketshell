import Foundation

extension SessionResolver {
    static let paneSides: Set<String> = ["left", "right", "top", "bottom"]

    // "All right" and "right now" are not directions, even when the tool supplied an exact pane ID.
    static func namedSides(in turn: String) -> Set<String> {
        let phrase = " " + AgentResolver.normalize(turn) + " "
        return paneSides.filter { side in
            phrase == " \(side) " || phrase.hasSuffix(" the \(side) ") || phrase.contains(" on the \(side) ")
                || ["pane", "split", "one", "side", "hand"].contains { phrase.contains(" \(side) \($0) ") }
        }
    }

    static func closeTarget(in turn: String, previous: String?) -> String {
        let words = AgentResolver.normalize(turn).split(separator: " ").map(String.init)
        let verb = words.lastIndex(where: UserOrder.Verb.close.words.contains)
        var object = (verb.map { words[($0 + 1)...] } ?? words[...]).joined(separator: " ")
            .replacing(/\b(?:right now|right away)\b/, with: "now")
            .replacing(/(?: (?:please|now|then|for me))+$/, with: "")
        if let verb, words[verb] == "shut" { object = object.replacing(/^down | down$/, with: "") }
        if let verb, object == "it" || object.isEmpty {
            let prefix = words[..<verb].joined(separator: " ")
            // Only a standalone noun phrase can supply the object in "the right pane, close it".
            if prefix.wholeMatch(of: /(?:the )?\w+ (?:hand )?(?:pane|split|side)/) != nil {
                return prefix
            }
            if let previous, !UserOrder.meansCurrent(turn), namedSides(in: prefix).isEmpty,
                UserOrder.gives(.close, in: turn),
                UserOrder.elsewhere.isDisjoint(with: ConfirmationGate.words(previous + " " + prefix))
            {
                let phrase = " " + AgentResolver.normalize(previous) + " "
                let sides = paneSides.filter { phrase.contains(" on the \($0) ") || phrase.contains(" \($0) pane ") }
                if sides.count == 1, let side = sides.first { return side }
            }
        }
        return object
    }

    static func identifies(_ pane: BrainSession, by side: String, in object: String) -> Bool {
        var name = object.replacing(/^(?:the|that)\s/, with: "")
            .replacing(/( on the \w+) side$/, with: { String($0.1) })
        if let parent = pane.parent {
            let suffix = " in " + AgentResolver.normalize(parent)
            if name.hasSuffix(suffix) { name.removeLast(suffix.count) }
        }
        if name == side { return true }
        if name.hasPrefix(side + " ") {
            name.removeFirst(side.count + 1)
            name = name.replacing(/^hand\s/, with: "")
        } else if name.hasSuffix(" on the " + side) {
            name.removeLast((" on the " + side).count)
        } else {
            return false
        }
        let label = name.replacing(/(?:^| )(?:herdr )?(?:pane|split|side|one)$/, with: "")
        return label.isEmpty
            || [pane.name, pane.aka, pane.agent].compactMap { $0 }.map(AgentResolver.normalize)
                .contains(label)
    }
}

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
        let object = SessionResolver.closeTarget(in: turn, previous: spokenTurns?.dropLast().last)
        let said = PromptFidelity.content(object)
        if SessionResolver.identifies(target, by: side, in: object) {
            if SessionResolver.positional([side, "pane"], in: all)?.id == target.id { return nil }
            return "Open that tab before choosing a pane by side. Nothing was closed."
        }
        if SessionResolver.paneSides.isDisjoint(with: said) {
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
