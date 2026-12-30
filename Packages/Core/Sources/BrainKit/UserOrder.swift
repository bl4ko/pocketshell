import Foundation
import MonitorKit

public enum UserOrder {
    enum Verb {
        case start, close, interrupt, approve, skipPermissions, run, type

        var words: Set<String> {
            switch self {
            case .start: ["start", "open", "create", "launch", "make", "begin", "spin"]
            case .close: ["close", "exit", "quit", "kill", "end", "terminate", "shut"]
            case .interrupt: ["interrupt", "stop", "cancel", "abort", "halt", "pause", "escape"]
            case .approve: ["approve", "allow", "accept", "confirm", "proceed"]
            case .skipPermissions: ["skip", "bypass", "disable"]
            case .run: ["run", "start", "execute", "launch"]
            case .type: ["type", "run", "enter", "write", "execute", "send", "paste"]
            }
        }
    }

    public static let stopWindow: TimeInterval = 3

    // Fails closed: only a clause that starts with the verb, after a known lead-in, is an order. The rest is asked.
    static func gives(_ verb: Verb, in turn: String) -> Bool {
        var ordered = false
        var opening = true
        for sentence in sentences(turn) {
            var question = sentence.isQuestion
            for clause in sentence.clauses {
                if opening, clause.allSatisfy(corrections.contains) { continue }
                opening = false
                var commanding = true
                for part in clause.split(whereSeparator: { $0 == "and" || $0 == "then" }) {
                    var rest = part
                    while !verb.words.contains(rest.first ?? ""), let lead = leads.first(where: rest.starts(with:)) {
                        if requests.contains(lead) { question = false }
                        rest = rest.dropFirst(lead.count)
                    }
                    guard !rest.contains(where: isDoubt) else { return false }
                    guard let first = rest.first else { continue }
                    if ordered, rest.count <= 2, Verb.interrupt.words.contains(first) { return false }
                    if commanding, !question, verb.words.contains(first) { ordered = true }
                    commanding = commanding && commands.contains(first)
                }
            }
        }
        return ordered
    }

    static func sentences(_ turn: String) -> [(clauses: [[String]], isQuestion: Bool)] {
        var sentences: [(clauses: [[String]], isQuestion: Bool)] = []
        var clauses: [[String]] = [[]]
        for token in turn.split(whereSeparator: \.isWhitespace) {
            clauses[clauses.count - 1] += ConfirmationGate.words(String(token))
            guard let mark = token.last(where: { !"\"'”’»)".contains($0) }) else { continue }
            if ".!?;…".contains(mark) {
                sentences.append((clauses, mark == "?"))
                clauses = [[]]
            } else if ",:–—-".contains(mark) {
                clauses.append([])
            }
        }
        return sentences + [(clauses, false)]
    }

    /// `pool` holds the agents the order can be about: "interrupt it" means the only one that works.
    static func names(
        _ agent: BrainAgent, among agents: [BrainAgent], pool: (BrainAgent) -> Bool = { _ in true }, in turn: String
    ) -> Bool {
        let key = AgentResolver.normalize(turn)
        let score = AgentResolver.score(key, agent)
        let others = agents.filter { $0.id != agent.id }
        let rival = others.map { AgentResolver.score(key, $0) }.max() ?? 0
        return score > rival
            || (score == rival && (meansCurrent(turn) ? agent.isCurrent : !others.contains(where: pool)))
    }

    static func names(
        _ session: BrainSession, among others: [BrainSession], pool: (BrainSession) -> Bool, payload: String?,
        in turn: String
    ) -> Bool {
        var said = Set(PromptFidelity.words(turn))
        if turn.firstMatch(of: /(?i)\b(1|(tab|window|pane|workspace|number) one)\b/) == nil { said.remove("1") }
        let sides = SessionResolver.paneSides.intersection(SessionResolver.addressWords(in: turn, excluding: payload))
        if let side = session.paneSide, !sides.isEmpty, sides != [side] { return false }
        func score(_ session: BrainSession) -> Int {
            var matches = Set(PromptFidelity.words(session.spokenName)).subtracting(places).intersection(said)
            if let side = session.paneSide, !sides.contains(side) { matches.remove(side) }
            return matches.count
        }
        let own = score(session)
        let rival = others.map(score).max() ?? 0
        if own > rival { return true }
        guard own == rival else { return false }
        if meansCurrent(turn) { return session.isCurrent }
        return !others.contains(where: pool) || (session.isCurrent && payload != nil && rival == 0)
    }

    static func namesKind(_ kind: String, in turn: String) -> Bool {
        PromptFidelity.words(turn).contains(kind)
    }

    static func namesKind(in turn: String) -> Bool {
        [AgentKind.claude, .codex].contains { namesKind($0.rawValue, in: turn) }
    }

    /// A short answer to "Claude or Codex?" that completes the order in the turn before.
    static func isDetail(_ turn: String) -> Bool {
        let said = ConfirmationGate.words(turn)
        return said.count <= 8 && !turn.contains("?") && !questions.contains(said.first ?? "")
            && !said.contains(where: isDoubt) && (namesKind(in: turn) || namesPlace(in: [turn]))
    }

    private static func isDoubt(_ word: String) -> Bool { doubts.contains(word) || word.hasSuffix("n't") }

    static func namesPlace(in turns: [String]) -> Bool {
        turns.suffix(2).contains { !shells.isDisjoint(with: PromptFidelity.words($0)) }
    }

    private static let shells: Set<String> = [
        "tab", "tabs", "window", "windows", "shell", "terminal", "pane", "split", "workspace",
    ]
    static func startsAsQuestion(_ clause: [String]) -> Bool {
        var rest = clause[...]
        while !questions.contains(rest.first ?? ""), let lead = leads.first(where: rest.starts(with:)) {
            rest = rest.dropFirst(lead.count)
        }
        return questions.contains(rest.first ?? "") || rest.starts(with: ["tell", "me"])
    }

    private static let requests: [[String]] = [
        ["can", "you"], ["could", "you"], ["would", "you"], ["will", "you"],
    ]
    static let leads: [[String]] =
        requests
        + [
            "i want you to", "i need you to", "i'd like you to", "i want to", "i'd like to", "i told you to",
            "i asked you to", "i said", "you can", "let's", "go ahead", "go", "say", "press", "hit", "uh", "um", "hmm",
            "oh", "okay", "ok", "so", "well", "please", "yes", "yeah", "yep", "sure", "right", "hey", "now", "just",
            "also", "alright", "actually",
        ].map { $0.components(separatedBy: " ") }
    private static let questions: Set<String> = [
        "what", "what's", "why", "how", "where", "which", "who", "did", "does", "do", "is", "are", "was", "has", "have",
    ]
    private static let corrections: Set<String> = ["no", "nope", "nah", "wait"]
    private static let commands: Set<String> = [
        Verb.start, .close, .interrupt, .approve, .skipPermissions, .run, .type,
    ].reduce(into: [
        "commit", "push", "merge", "save", "finish", "test", "fix", "read", "show", "check", "tell", "ask", "give",
        "switch", "open",
    ]) { $0.formUnion($1.words) }
    private static let doubts: Set<String> = [
        "no", "not", "never", "nope", "nah", "cannot", "dont", "cant", "wont", "shouldnt", "didnt", "if", "unless",
        "until", "till", "before", "after", "once", "when", "whenever", "while", "soon", "moment", "long", "provided",
        "assuming", "case", "condition", "or", "maybe", "perhaps", "should", "later", "tomorrow", "tonight", "minute",
        "minutes", "hour", "hours", "seconds", "bit", "eventually", "morning", "afternoon", "evening", "week", "day",
        "days", "wait", "hold", "hang", "but", "instead", "actually", "forget",
        "nevermind", "says", "said", "say", "asks", "asked", "told", "wrote",
    ]
    private static let places: Set<String> = ["the", "tab", "window", "pane", "session", "workspace", "in", "of", "a"]
}

extension AgentToolbox {
    private var lastTurn: String? { spokenTurns?.last }

    func notice(for action: AgentAction, agent: BrainAgent?) -> String? {
        guard let turn = lastTurn, let agent else { return nil }
        let named = UserOrder.names(
            agent, among: agents,
            pool: { other in
                switch action {
                case .key(_, .enter): other.status == .waiting
                case .key: other.status == .busy
                default: true
                }
            }, in: turn)
        guard named else { return nil }
        let name = agent.spokenName
        switch action {
        case .close where UserOrder.gives(.close, in: turn): return "Closing \(name)."
        case .key(_, .enter) where UserOrder.gives(.approve, in: turn): return "Approving what \(name) asks."
        case .key(_, .esc) where UserOrder.gives(.interrupt, in: turn),
            .key(_, .ctrlC) where UserOrder.gives(.interrupt, in: turn):
            return "Interrupting \(name)."
        default: return nil
        }
    }

    func notice(for action: SessionAction) -> String? {
        guard let turn = lastTurn, let sessions else { return nil }
        func target(
            _ id: String?, payload: String? = nil, typing: Bool = false,
            among pool: (BrainSession) -> Bool = { _ in true }
        ) -> String? {
            let all = sessions.sessions
            guard let session = all.first(where: { $0.id == id }) else { return nil }
            let own = sessions.terminal(session, typing: typing)
            let others = all.filter { sessions.terminal($0, typing: typing) != own }
            guard UserOrder.names(session, among: others, pool: pool, payload: payload, in: turn) else { return nil }
            return session.spokenName
        }
        switch action {
        case .close(let id) where UserOrder.gives(.close, in: turn):
            guard let session = sessions.sessions.first(where: { $0.id == id }) else { return nil }
            let noun = session.kind == .tmuxSession && UserOrder.meansCurrent(turn) ? "tmux" : session.kind.noun
            if sessions.endsMoreThanShown(session), !ConfirmationGate.words(turn).contains(noun) { return nil }
            return target(id).map { "Closing the \($0)." }
        case .skipPermissions(let id) where UserOrder.gives(.skipPermissions, in: turn):
            return target(id, among: { $0.agent != nil }).map { "Turning off permission prompts in the \($0)." }
        case .key(let id, .esc) where UserOrder.gives(.interrupt, in: turn),
            .key(let id, .ctrlC) where UserOrder.gives(.interrupt, in: turn):
            return target(id, typing: true, among: { $0.agent != nil && $0.status == .busy }).map {
                "Interrupting the \($0)."
            }
        case .send(let id, let text, let enter)
        where UserOrder.gives(.type, in: turn) && PromptFidelity.isVerbatim(text, turns: [turn]):
            return target(id, payload: text).map { "\(enter ? "Running" : "Typing") «\(text)» in the \($0)." }
        case .snippet(let name, let id) where UserOrder.gives(.run, in: turn):
            guard !Set(PromptFidelity.content(name)).isDisjoint(with: PromptFidelity.content(turn)) else { return nil }
            guard let id else { return "Running the snippet \(name)." }
            return target(id, payload: name).map { "Running the snippet \(name) in the \($0)." }
        default: return nil
        }
    }

    func ordersStart(_ kind: String?) -> Bool {
        guard let turns = spokenTurns, let last = turns.last else { return false }
        if UserOrder.gives(.start, in: last) { return kind.map { UserOrder.namesKind($0, in: last) } ?? true }
        guard let order = turns.dropLast().last, UserOrder.gives(.start, in: order),
            !UserOrder.namesKind(in: order), UserOrder.isDetail(last)
        else { return false }
        return kind.map { UserOrder.namesKind($0, in: last) } ?? true
    }

    func announce(_ action: AgentAction, _ notice: String, prompt: InteractivePrompt? = nil) -> String {
        let replaced = gate.hold(action, question: notice, announced: true, prompt: prompt)
        return Self.noting(
            replaced,
            in: Self.json([
                "status": "announced", "announcement": notice,
                "instruction": "The app says this now and does it a moment later unless the user stops it. Do not call "
                    + "the tool again.",
            ]))
    }

    static func noting(_ replaced: [String], in result: String) -> String {
        guard !replaced.isEmpty,
            var object = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any]
        else { return result }
        object["replaced_unsent"] = replaced
        object["replaced_note"] =
            "These earlier messages were not sent, because this one replaced them. If the user still wants them too, "
            + "send one message with both parts."
        return json(object)
    }

    func sendPrompt(_ text: String, gist: String?, to agent: BrainAgent) async -> String {
        let action = AgentAction.sendPrompt(agentID: agent.id, text: text)
        guard let turns = spokenTurns else { return await request(action, agent: agent) }
        let name = agent.shortName(among: agents, others.agents)
        if PromptFidelity.isVerbatim(text, turns: turns) {
            guard SafetyPolicy.mentionsRisk(text) else {
                let result = await request(action, agent: agent)
                guard Self.failure(result) == nil else { return result }
                return Self.noting(gate.withdrawMessages(replacedBy: action), in: result)
            }
            return announce(action, PromptFidelity.notice(text, agent: name))
        }
        guard let gist, !gist.isEmpty else {
            return Self.error(
                "This is not the user's own wording. Pass gist: one short sentence that says what it asks.")
        }
        let unsaid = SafetyPolicy.risks(in: text).subtracting(SafetyPolicy.risks(in: turns.joined(separator: " ")))
        guard unsaid.isEmpty else {
            return await hold(action, question: PromptFidelity.riskQuestion(gist, unsaid, agent: name))
        }
        return announce(action, PromptFidelity.notice(gist, agent: name))
    }
}
