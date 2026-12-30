import Foundation

extension SessionResolver {
    static let paneSides: Set<String> = ["left", "right", "top", "bottom"]

    // "Do it right now" has no side. "On the right now" still names the right pane.
    private static func withoutTiming(_ phrase: String) -> String {
        phrase.replacing(/\b(the )?right (?:now|away)\b/) { $0.1 == nil ? "now" : "the right" }
    }

    private static func normalizedAddress(_ text: String) -> String {
        AgentResolver.normalize(text.replacing(/['’]/, with: ""))
    }

    private static let typingLeads = UserOrder.leads.map { $0.map(normalizedAddress) }

    static func addressWords(in turn: String, excluding payload: String? = nil) -> [String] {
        var address = " " + normalizedAddress(turn) + " "
        if let payload, let range = address.range(of: " " + normalizedAddress(payload) + " ") {
            address.replaceSubrange(range, with: " ")
        }
        address = withoutTiming(address).replacing(/\ball right\b/, with: "")
        return address.split(separator: " ").map(String.init)
    }

    // Keep the entire destination. A side can describe a neighboring pane or one the user excluded.
    static func typingDestination(_ words: [String]) -> String? {
        var rest = words[...]
        while let last = rest.last, ["please", "now", "then"].contains(last) { rest = rest.dropLast() }
        if rest.suffix(2).elementsEqual(["for", "me"]) { rest = rest.dropLast(2) }
        while let first = rest.first, !paneSides.contains(first),
            let lead = typingLeads.first(where: rest.starts(with:))
        {
            rest = rest.dropFirst(lead.count)
            if rest.first == "and" { rest = rest.dropFirst() }
        }
        let verbs = UserOrder.Verb.type.words.union(UserOrder.Verb.run.words)
        var address: String
        if let verb = rest.firstIndex(where: verbs.contains) {
            let before = rest[..<verb].joined(separator: " ")
            let after = rest[(verb + 1)...].joined(separator: " ")
                .replacing(/^(?:the )?(?:command|snippet)(?: |$)/, with: "")
            guard before.isEmpty || after.isEmpty else { return nil }
            address = before.isEmpty ? after : before
            if paneSides.contains(address) { return nil }
        } else {
            address = rest.joined(separator: " ")
        }
        let name = address.replacing(/^(?:(?:it|that) )?(?:in|on|to|into)\s/, with: "")
        return name.isEmpty ? nil : name
    }

    static func closeTarget(in turn: String, previous: String?) -> String {
        let words = AgentResolver.normalize(turn).split(separator: " ").map(String.init)
        let verb = words.lastIndex(where: UserOrder.Verb.close.words.contains)
        var object = withoutTiming((verb.map { words[($0 + 1)...] } ?? words[...]).joined(separator: " "))
            .replacing(/(?: (?:please|now|then|for me))+$/, with: "")
        if let verb, words[verb] == "shut" { object = object.replacing(/^down | down$/, with: "") }
        if verb == nil { object = object.replacing(/^(?:(?:yes|yeah|yep|ok|okay|please)\s)+/, with: "") }
        if let verb, object == "it" || object.isEmpty {
            let prefix = words[..<verb].joined(separator: " ")
            // Only a standalone noun phrase can supply the object in "the right pane, close it".
            if prefix.wholeMatch(of: /(?:the )?\w+ (?:hand )?(?:pane|split|side|shell|terminal)/) != nil {
                return prefix
            }
            if let previous, !UserOrder.meansCurrent(turn), paneSides.isDisjoint(with: addressWords(in: prefix)),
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

    static func identifies(_ pane: BrainSession, by side: String? = nil, in object: String) -> Bool {
        var name = object.replacing(/^(?:the|that|my|this)\s/, with: "")
            .replacing(/( on the \w+) side$/, with: { String($0.1) })
        if pane.agent == nil { name = name.replacing(/\s(?:it s|it is|which is) empty$/, with: "") }
        if let parent = pane.parent {
            let suffix = " in " + AgentResolver.normalize(parent)
            if name.hasSuffix(suffix) {
                name.removeLast(suffix.count)
            } else if let tab = name.firstMatch(of: /\sin (tab .+)$/), suffix.hasSuffix(" " + tab.1) {
                name.removeLast(tab.0.count)
            }
        }
        if pane.agent == nil { name = name.replacing(/\s(?:shell|terminal)$/, with: "") }
        if let side {
            if name == side { return true }
            if name.hasPrefix(side + " ") {
                name.removeFirst(side.count + 1)
                name = name.replacing(/^hand\s/, with: "")
            } else if name.hasSuffix(" on the " + side) {
                name.removeLast((" on the " + side).count)
            } else {
                return false
            }
        }
        let label = name.replacing(/(?:^| )(?:herdr )?(?:pane|split|side|one)$/, with: "")
        if label.isEmpty { return side != nil }
        if label.wholeMatch(of: /(?:empty )?(?:shell|terminal)|empty/) != nil { return pane.agent == nil }
        return [pane.name, pane.aka, pane.agent].compactMap { $0 }.map(AgentResolver.normalize).contains(label)
    }
}

extension SessionToolbox {
    func withTypingTarget(
        _ name: String?, payload: String, refresh: @MainActor () async -> Void, _ body: (BrainSession) async -> Outcome
    ) async -> Outcome {
        await withTarget(name, refresh: refresh) { session in
            guard let turn = self.spokenTurns?.last else { return await body(session) }
            let words = SessionResolver.addressWords(in: turn, excluding: payload)
            let excludes = !UserOrder.elsewhere.isDisjoint(with: words)
            let namesPane =
                words.contains { ["pane", "split", "side"].contains($0) }
                || (words.contains("one") && SessionResolver.statedKinds(words).isEmpty)
            guard
                excludes || !SessionResolver.paneSides.isDisjoint(with: words)
                    || namesPane || words.contains("terminal") || words.contains("shell")
            else { return await body(session) }
            let panes = SessionResolver.visibleSplit(in: self.sessions)
            if panes.isEmpty {
                guard session.isHerdr, words.contains("shell") else { return await body(session) }
                guard self.resolvedTargetInfo(session).agent == nil else {
                    return .done(
                        Self.error("That pane runs an agent. Which shell should receive this? Nothing was typed."))
                }
            }
            guard !excludes, let address = SessionResolver.typingDestination(words),
                let requested = self.typingSession(address, in: panes),
                let destination = self.endpoint(requested)
            else {
                // A single shell can be part of an order like “open a new shell and run ls”.
                if panes.isEmpty && !excludes && session.isCurrent { return await body(session) }
                return .done(Self.error("Which pane should receive this? Ask for its name or side. Nothing was typed."))
            }
            guard self.endpoint(session) == destination else {
                return .done(Self.which(panes.isEmpty ? [requested] : panes))
            }
            return await body(requested)
        }
    }

    private func typingSession(_ address: String, in panes: [BrainSession]) -> BrainSession? {
        // Herdr numbers tabs and workspaces, not panes. Their numbers are searchable in the full catalog.
        let phrase = PromptFidelity.words(address).joined(separator: " ")
        if phrase.firstMatch(of: /\b(?:pane|split|shell|terminal) (?:number )?\d+\b/) != nil { return nil }
        if let current = address.wholeMatch(of: /(?:this|(?:the )?current) (pane|split|shell|terminal|one)/) {
            return panes.first { $0.isCurrent && (current.1 != "shell" || $0.agent == nil) }
        }
        let sides = SessionResolver.paneSides.intersection(address.split(separator: " ").map(String.init))
        if let side = sides.first {
            guard sides.count == 1 else { return nil }
            return panes.first { $0.paneSide == side && SessionResolver.identifies($0, by: side, in: address) }
        }
        let catalog = sessions
        let label = address.replacing(/^(?:the|my|that|this|an?)\s/, with: "")
        if let terminal = label.wholeMatch(of: /(.+) (shell|terminal)/), terminal.1 != "empty" {
            guard let named = namedTerminal(String(terminal.1), in: catalog),
                terminal.2 != "shell" || named.agent == nil
            else { return nil }
            return named
        }
        // The general typing resolver groups a workspace with the first pane that receives its keys.
        let all = catalog.filter { $0.kind == .herdrPane }
        let matches: [BrainSession]
        if let parent = label.wholeMatch(of: /(?:herdr )?(pane|split|shell|terminal) in (.+)/) {
            guard
                case .found(let group) = exact(
                    String(parent.2), among: { [.herdrWorkspace, .herdrTab].contains($0.kind) })
            else { return nil }
            let children: [BrainSession]
            switch group.place {
            case .tab(_, .herdr) where group.isCurrent && UserOrder.meansCurrent(String(parent.2)):
                children = panes
            case .herdrTab(let host, _, let tab):
                children = SessionResolver.panes(in: all, host: host, tab: tab)
            case .herdrWorkspace(let host, let workspace):
                children = all.filter {
                    if case .herdrPane(host, workspace, _, _) = $0.place { return true }
                    return false
                }
            default: return nil
            }
            matches = parent.1 == "shell" ? children.filter { $0.agent == nil } : children
        } else {
            matches = all.filter { SessionResolver.identifies($0, in: label) }
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func namedTerminal(_ name: String, in catalog: [BrainSession]) -> BrainSession? {
        let matches = catalog.filter { item in
            [.tab, .herdrTab, .herdrPane, .tmuxWindow].contains(item.kind)
                && [item.name, item.aka, item.agent].compactMap { $0 }.map(AgentResolver.normalize).contains(name)
        }
        let groups = Dictionary(grouping: matches) { terminal($0, typing: false) }
        guard groups.count == 1, let match = matches.first else { return nil }
        switch match.place {
        case .tab(_, .shell), .herdrPane:
            return match
        case .herdrTab(let host, _, let tab):
            let children = SessionResolver.panes(in: catalog, host: host, tab: tab)
            return children.count == 1 ? children.first : nil
        case .tab(_, .tmux), .tmuxWindow:
            guard case .tmux(let pane) = endpoint(match),
                layout.windows.contains(where: { $0.paneID == pane && $0.panes == 1 })
            else { return nil }
            return match
        default: return nil
        }
    }

    func splitCloseQuestion(for agent: BrainAgent) -> String? {
        guard let session = session(for: agent) else { return nil }
        return splitCloseQuestion(for: session)
    }

    func splitCloseQuestion(for target: BrainSession) -> String? {
        guard case .herdrPane(let host, _, let tab, _) = target.place, let turn = spokenTurns?.last
        else { return nil }
        let all = sessions
        let panes = SessionResolver.panes(in: all, host: host, tab: tab)
        let object = SessionResolver.closeTarget(in: turn, previous: spokenTurns?.dropLast().last)
        let said = PromptFidelity.content(object)
        guard let side = target.paneSide else {
            if panes.count > 1, !SessionResolver.paneSides.isDisjoint(with: said) {
                return "I can't verify that side of the split. Nothing was closed."
            }
            return nil
        }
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
