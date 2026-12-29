import Foundation
import MonitorKit
import TmuxKit

public enum AgentAction: Equatable, Sendable {
    case sendPrompt(agentID: String, text: String)
    case answer(agentID: String, digit: String)
    case choose(agentID: String, choice: PromptChoice)
    case key(agentID: String, key: AgentKey)
    case focus(agentID: String)
    case start(kind: AgentKind, directory: String?)
    case close(agentID: String)
    case session(SessionAction)
}

public struct PendingConfirmation: Equatable, Sendable {
    public let action: AgentAction
    public let question: String
    public let announced: Bool
    public let prompt: InteractivePrompt?

    public init(action: AgentAction, question: String, announced: Bool = false, prompt: InteractivePrompt? = nil) {
        self.action = action
        self.question = question
        self.announced = announced
        self.prompt = prompt
    }

    /// Words about something else do not cancel it, unlike an action that is hard to undo.
    var isOrderedMessage: Bool {
        guard announced, case .sendPrompt(_, let text) = action else { return false }
        return !SafetyPolicy.mentionsRisk(text)
    }
}

public struct ConfirmationGate: Sendable {
    public enum Resolution: Equatable, Sendable {
        case none
        case confirmed(PendingConfirmation)
        case declined(PendingConfirmation)
        case kept(PendingConfirmation)
    }

    public private(set) var pending: PendingConfirmation?
    /// Ordered messages that must be announced again before they are sent. No yes confirms them.
    private(set) var waiting: [PendingConfirmation] = []

    public init() {}

    /// Returns the unsent messages that this action replaced.
    @discardableResult
    public mutating func hold(
        _ action: AgentAction, question: String, announced: Bool = false, prompt: InteractivePrompt? = nil
    ) -> [String] {
        let replaced = withdrawMessages(replacedBy: action)
        setAside()
        pending = PendingConfirmation(action: action, question: question, announced: announced, prompt: prompt)
        return replaced
    }

    /// A newer message to the same agent, or the same text to another agent, replaces an unsent one.
    mutating func withdrawMessages(replacedBy action: AgentAction) -> [String] {
        guard case .sendPrompt(let agent, let text) = action else { return [] }
        var replaced: [String] = []
        func isReplaced(_ held: PendingConfirmation) -> Bool {
            guard case .sendPrompt(let to, let old) = held.action, to == agent || old == text else { return false }
            if old != text { replaced.append(old) }
            return true
        }
        waiting.removeAll(where: isReplaced)
        if let pending, isReplaced(pending) { self.pending = nil }
        return replaced
    }

    mutating func setAside() {
        if let pending, pending.isOrderedMessage { waiting.append(pending) }
        pending = nil
    }

    @discardableResult
    mutating func raise(latest: Bool = false) -> PendingConfirmation? {
        guard pending == nil, !waiting.isEmpty else { return nil }
        pending = latest ? waiting.removeLast() : waiting.removeFirst()
        return pending
    }

    public mutating func resolve(userTurn: String) -> Resolution {
        let words = Self.words(userTurn)
        guard !words.allSatisfy(Self.fillers.contains) || userTurn.contains(where: \.isNumber) else { return .none }
        guard let pending else { return .none }
        self.pending = nil
        if pending.announced ? Self.isOnlyYes(userTurn, pending) : Self.confirms(userTurn, pending.action) {
            return .confirmed(pending)
        }
        if pending.isOrderedMessage, !Self.refuses(userTurn) {
            waiting.append(pending)
            return .kept(pending)
        }
        return .declined(pending)
    }

    /// A refusal or a correction of a held message. A doubtful one counts, because the app then says "Not sent.".
    static func refuses(_ text: String) -> Bool {
        let clauses = UserOrder.sentences(text).flatMap(\.clauses).filter { !$0.isEmpty }
        let said = clauses.joined()
        if said.count <= 5, !text.contains("?"), !clauses.contains(where: isNewOrder),
            said.contains(where: refusing.union(corrections).union(["later"]).contains)
        {
            return true
        }
        return clauses.contains { clause in
            if isNewOrder(clause) { return clause.contains("instead") }
            let phrase = " \(clause.joined(separator: " ")) "
            return refusing.contains(withoutLeads(clause).first ?? "") || clause.contains(where: corrections.contains)
                || (doubts + hesitations).contains { phrase.contains(" \($0) ") }
                || (clause.contains(where: isRefusing) && clause.contains(where: sendWords.union(pronouns).contains))
        }
    }

    /// "Don't send that message" is about a held message, whatever the app asked last.
    static func refusesSending(_ text: String) -> Bool {
        UserOrder.sentences(text).flatMap(\.clauses).contains { clause in
            guard !isNewOrder(clause), let refusal = clause.firstIndex(where: isRefusing) else { return false }
            return clause[refusal...].contains(where: sendWords.contains)
        }
    }

    /// "Tell Codex to stop the server" and "why is it not sent" are about something else than the held message.
    private static func isNewOrder(_ clause: [String]) -> Bool {
        let words = withoutLeads(clause)
        return ["tell", "ask", "why"].contains(words.first ?? "") && !words.starts(with: ["ask", "me"])
            && !" \(words.joined(separator: " ")) ".contains(" never mind ")
    }

    private static func isRefusing(_ word: String) -> Bool {
        refusing.contains(word) || removals.contains(word) || word.hasSuffix("n't")
    }

    private static func withoutLeads(_ clause: [String]) -> ArraySlice<String> {
        var rest = clause[...]
        while let lead = UserOrder.leads.first(where: rest.starts(with:)) { rest = rest.dropFirst(lead.count) }
        return rest
    }

    /// The waiting messages these words refuse. With another message pending, "that message" is the pending one.
    mutating func dropRefused(_ text: String) -> [PendingConfirmation] {
        guard Self.refusesSending(text) else { return [] }
        let several = Self.words(text).contains(
            where: ["them", "these", "those", "any", "all", "both", "messages"].contains)
        if !several, case .sendPrompt = pending?.action { return [] }
        return dropWaiting()
    }

    mutating func dropWaiting() -> [PendingConfirmation] {
        defer { waiting = [] }
        return waiting
    }

    public static func confirms(_ text: String, _ action: AgentAction) -> Bool {
        if isAffirmative(text) { return true }
        guard case .choose(_, let choice) = action, !choice.labels.isEmpty else { return false }
        let said = droppingLabel(words(text), choice)
        if isAffirmative(said.joined(separator: " ")) { return true }
        guard !said.contains(where: negations.contains) else { return false }
        let options = zip(choice.numbers, choice.labels).map { InteractivePrompt.Option(number: $0, label: $1) }
        return ExplicitChoice.named(choice, by: text, in: options, plain: false)
    }

    /// "Yes, don't ask again" restates its option; "don't do it" does not, although the label also says "don't".
    private static func droppingLabel(_ said: [String], _ choice: PromptChoice) -> [String] {
        for label in choice.labels.map(words) {
            if label.first == "no", let verb = said.firstIndex(where: ["choose", "pick", "select"].contains),
                said[(verb + 1)...].first == "no"
            {
                return Array(said[..<verb] + said[(verb + 2)...])
            }
            for length in stride(from: min(said.count, label.count), through: min(3, label.count), by: -1) {
                for start in 0...(said.count - length) {
                    let run = said[start..<(start + length)]
                    guard (0...(label.count - length)).contains(where: { label[$0..<($0 + length)] == run }) else {
                        continue
                    }
                    return Array(said[..<start] + said[(start + length)...])
                }
            }
        }
        return said
    }

    // An announced action runs without a yes, so only an unqualified agreement runs it early.
    static func isOnlyYes(_ text: String, _ pending: PendingConfirmation) -> Bool {
        var agreeing = agreeing
        var said = text.contains(where: \.isNumber) ? ExplicitChoice.words(text) : words(text)
        switch pending.action {
        case .choose(_, let choice):
            let rest = droppingLabel(said, choice)
            if rest.count < said.count, rest.allSatisfy(agreeing.union(neutral).contains) { return true }
            if let row = ExplicitChoice.position(said.filter { !agreeing.union(neutral).contains($0) }, pending.prompt)
            {
                return [row] == choice.numbers
            }
        case .close, .session(.close): agreeing.insert("close")
        case .sendPrompt where said == ["sounds", "good"] && !text.contains("?"):
            return pending.isOrderedMessage
        case .sendPrompt, .session(.send): agreeing.insert("send")
        case .key(_, .esc), .key(_, .ctrlC): agreeing.insert("interrupt")
        default: break
        }
        said.removeAll(where: neutral.contains)
        return !said.isEmpty && said.allSatisfy(agreeing.contains)
    }

    public mutating func cancel() {
        pending = nil
    }

    public static func isAffirmative(_ text: String) -> Bool {
        let words = words(text)
        guard !words.isEmpty, words.count <= 7 else { return false }
        if words.contains(where: negations.contains) { return false }
        let phrase = " " + words.joined(separator: " ") + " "
        if hesitations.contains(where: { phrase.contains(" \($0) ") }) { return false }
        return affirmatives.contains { phrase.contains(" \($0) ") }
    }

    static func isRefusal(_ text: String) -> Bool {
        let words = words(text)
        return !words.isEmpty && words.allSatisfy(negations.contains)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    private static let fillers: Set<String> = [
        "uh", "um", "uhm", "umm", "er", "erm", "ah", "hmm", "hm", "mm", "so", "well",
    ]

    private static let negations: Set<String> = [
        "no", "not", "don't", "dont", "nope", "wait", "stop", "cancel", "never", "hold", "but", "instead",
        "nah", "actually", "later", "change",
        "abort", "hang", "forget", "leave", "nevermind",
    ]

    private static let refusing: Set<String> = [
        "no", "nope", "nah", "not", "never", "don't", "dont", "stop", "wait", "cancel", "abort",
        "hold", "hang", "forget", "nevermind", "leave", "scrap", "skip", "drop", "discard", "undo",
    ]
    private static let removals: Set<String> = [
        "delete", "remove", "ignore", "disregard", "erase", "scratch", "kill", "withdraw", "dismiss",
    ]
    private static let corrections: Set<String> = [
        "wrong", "instead", "rather", "meant", "rephrase", "reword", "rewrite", "differently", "mistake", "incorrect",
        "change", "changed",
    ]
    private static let doubts = [
        "i mean", "rid of", "take it back", "take that back", "think about", "let me think", "to think",
    ]
    private static let sendWords: Set<String> = [
        "send", "sent", "sending", "tell", "telling", "message", "messages",
    ]
    private static let pronouns: Set<String> = [
        "it", "this", "that", "that's", "them", "ask", "asking", "asked", "say", "saying", "said", "want", "need",
        "right", "yet",
    ]

    private static let hesitations = [
        "one second", "a second", "one sec", "a sec", "one moment", "a moment", "one minute", "a minute",
    ]

    private static let affirmatives = [
        "yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go ahead", "do it", "confirm", "confirmed",
        "please do", "absolutely", "correct", "affirmative", "send it", "approve it", "go for it", "right",
        "of course", "definitely", "that's right", "allow", "allow it", "approve", "proceed", "choose it", "pick it",
        "select it", "that one", "alright", "all right",
    ]

    private static let agreeing: Set<String> = [
        "yes", "yeah", "yep", "yup", "sure", "ok", "okay", "alright", "right", "absolutely", "correct", "affirmative",
        "definitely", "confirm", "confirmed", "approve", "proceed", "go", "do", "good", "great", "perfect", "fine",
        "thanks", "thank",
    ]
    private static let neutral: Set<String> = fillers.union([
        "it", "that", "that's", "all", "ahead", "please", "now", "you", "and",
    ])
}

public enum SafetyPolicy {
    public static func question(for action: AgentAction, agent: BrainAgent?, screen: String?) -> String? {
        let name = agent?.spokenName ?? "the agent"
        let waiting = screen.map { AgentStatus.classify($0) == .waiting } ?? (agent?.status == .waiting)
        let approval = screen.map(isApprovalPrompt) ?? (agent?.status == .waiting)
        switch action {
        case .sendPrompt, .focus:
            return nil
        case .key(_, let key):
            switch key {
            case .esc, .ctrlC:
                let busy =
                    screen.map { AgentStatus.classify($0) == .busy || QueuedQuestions.collapsed(in: $0) != nil }
                    ?? false
                guard busy || agent?.status == .busy else { return nil }
                return "Should I interrupt \(name)?"
            case .enter:
                let queued = screen.map(QueuedQuestions.isOpen) ?? false
                guard queued || (waiting && (approval || mentionsRisk(screen ?? ""))) else { return nil }
                return "Should I approve what \(name) is asking?"
            }
        case .answer(_, let digit):
            let label = AgentControl.optionLabel(digit, screen: screen)
            if let label, let effect = effect(of: label) {
                return "Should I choose «\(Self.short(label))» for \(name)? \(effect)"
            }
            let choice = label.map { "option \(digit), \(Self.short($0))," } ?? "option \(digit)"
            if screen == nil || approval || mentionsRisk((screen ?? "") + " " + (label ?? "")) {
                return "Should I choose \(choice) for \(name)?"
            }
            return nil
        case .choose(_, let choice):
            return question(for: choice, name: name, approval: approval, screen: screen)
        case .start(let kind, let directory):
            return "Should I start a new \(kind.displayName) session"
                + (directory.map { " in \(($0 as NSString).lastPathComponent)" } ?? "") + "?"
        case .close:
            return agent?.status == .busy
                ? "\(name) is working right now. Should I close it anyway?" : "Should I close \(name)?"
        case .session:
            return nil
        }
    }

    static func question(for choice: PromptChoice, name: String, approval: Bool, screen: String?) -> String? {
        switch choice.action {
        case .cancel, .toggle:
            return nil
        case .submit:
            guard let prompt = screen.flatMap(InteractivePrompt.read),
                prompt.reviewIncomplete || prompt.isSubmitConfirmation
            else { return nil }
            let open = prompt.tabs.filter { !$0.answered }.map(\.label)
            return "Not every question is answered"
                + (open.isEmpty ? "" : " (\(open.joined(separator: ", ")) still open)")
                + ". Should I submit \(name)'s answers anyway?"
        case .select:
            for label in choice.labels {
                if let effect = effect(of: label) { return "Should I choose «\(short(label))» for \(name)? \(effect)" }
            }
            let picked =
                choice.labels.map { "«\(short($0))»" } + (choice.text.map { ["the answer «\(short($0))»"] } ?? [])
            let words = choice.labels.joined(separator: " ") + " " + (choice.text ?? "")
            guard screen == nil || approval || mentionsRisk((screen ?? "") + " " + words) else { return nil }
            return "Should I choose \(picked.joined(separator: " and ")) for \(name)?"
        }
    }

    static func grants(_ choice: PromptChoice, prompt: InteractivePrompt, approval: Bool) -> Bool {
        let picked = choice.labels + [choice.text].compactMap { $0 }
        if picked.contains(where: { effect(of: $0) != nil || mentionsRisk($0) }) { return true }
        let about = ([prompt.question] + prompt.context).joined(separator: " ")
        guard approval || mentionsRisk(about) else { return false }
        return picked.contains {
            ["yes", "allow", "approve", "accept", "proceed"].contains(ConfirmationGate.words($0).first ?? "")
        }
    }

    public static func effect(of label: String) -> String? {
        let text = label.lowercased().replacingOccurrences(of: "’", with: "'")
        if ["bypass", "skip permissions", "dangerously", "full access"].contains(where: text.contains) {
            return "From then on it runs every action without asking."
        }
        if text.contains("auto mode") {
            return "It switches to auto mode: from then on it decides by itself which actions run without asking."
        }
        if text.contains("auto-accept") || text.contains("accept edits") {
            return "From then on it edits files without asking."
        }
        if ["don't ask again", "always allow", "allow always", "remember"].contains(where: text.contains) {
            return "It will not ask again before actions like this one."
        }
        if text.contains("allow") && text.contains("session") {
            return "It will not ask again before actions like this one for the rest of this session."
        }
        return nil
    }

    public static func isApprovalPrompt(_ screen: String) -> Bool {
        guard AgentStatus.classify(screen) == .waiting else { return false }
        let tail = screen.split(separator: "\n").suffix(25).joined(separator: "\n").lowercased()
        return approvalMarkers.contains(where: tail.contains)
    }

    public static func mentionsRisk(_ text: String) -> Bool {
        !risks(in: text.split(separator: "\n").suffix(25).joined(separator: "\n")).isEmpty
    }

    static func risks(in text: String) -> Set<String> {
        Set(
            text.lowercased().matches(of: /\b(push|deploy|delete|release|rm|force|publish|drop|reset --hard)\b/)
                .map { String($0.1) })
    }

    private static func short(_ text: String) -> String {
        text.count > 60 ? String(text.prefix(60)) + "…" : text
    }

    private static let approvalMarkers = [
        "do you want", "would you like to run", "would you like to make", "would you like to proceed",
        "allow once", "allow always", "yes, proceed", "don't ask again", "approve", "ready to code",
        "exit plan mode", "keep planning", "auto-accept edits", "allow command", "permission",
    ]
}
