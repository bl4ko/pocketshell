/// "Stop voice mode" as an order. It must be a whole sentence or clause: talk about the command does not end the call.
enum StopCommand {
    static func isGiven(in turn: String) -> Bool {
        let sentences = UserOrder.sentences(turn).map { $0.clauses.filter { !$0.isEmpty } }.filter { !$0.isEmpty }
        if isOrder(sentences.flatMap { $0.joined() }) { return true }
        return sentences.indices.contains { index in
            let sentence = sentences[index]
            let later = sentences[(index + 1)...].joined()
            if isOrder(Array(sentence.joined())) { return later.allSatisfy(isGoodbye) }
            return sentence.indices.contains { clause in
                isOrder(sentence[clause]) && !sentence[..<clause].contains { leavesOpen($0) }
                    && (sentence[(clause + 1)...] + later).allSatisfy(isGoodbye)
            }
        }
    }

    /// Recognition can lose the word "stop" when the user speaks right after the voice.
    static func namesOnlyVoiceMode(_ turn: String) -> Bool {
        withoutLeads(ConfirmationGate.words(turn)) { name(in: $0)?.isEmpty == true }
    }

    /// Words before a pause that make the "stop voice mode" after it a part of a longer sentence.
    static func leavesOpen(_ turn: String) -> Bool {
        let words = ConfirmationGate.words(turn)
        guard let last = words.last, !withoutLeads(words, { $0.isEmpty }) else { return false }
        return openings.contains(last) || reports.contains(last) || last.hasSuffix("n't")
    }

    static func isOffered(in reply: String) -> Bool { AgentResolver.normalize(reply).contains(command) }

    static func isAsked(in reply: String) -> Bool {
        guard let last = UserOrder.sentences(reply).last(where: { !$0.clauses.joined().isEmpty }), last.isQuestion
        else {
            return false
        }
        let words = Array(last.clauses.joined())
        return isOrder(words) || offers.contains { words.starts(with: $0) && isOrder(Array(words.dropFirst($0.count))) }
    }

    private static let command = "stop voice mode"

    private static func leavesOpen(_ clause: [String]) -> Bool {
        !withoutLeads(clause) { $0.isEmpty }
            && (leavesOpen(clause.joined(separator: " ")) || clause.contains(where: reports.contains))
    }

    /// "Bye" or "I have to go" after the order, but not "it does not work".
    private static func isGoodbye(_ clause: [String]) -> Bool {
        withoutLeads(clause) { $0.isEmpty }
            || (goodbyes.contains(clause.first ?? "") && clause.count <= 10 && topics.isDisjoint(with: clause))
    }

    private static func isOrder(_ words: [String]) -> Bool {
        withoutLeads(words) { rest in
            for verb in verbs where rest.starts(with: verb) {
                let object = rest.dropFirst(verb.count)
                if let end = name(in: object), end.allSatisfy(endings.contains) { return true }
            }
            guard
                let tail = name(
                    in: rest.first.map(["turn", "shut", "switch"].contains) == true ? rest.dropFirst() : rest),
                let last = tail.first
            else { return false }
            return ["off", "stop", "end", "down"].contains(last) && tail.dropFirst().allSatisfy(endings.contains)
        }
    }

    private static func withoutLeads(_ words: [String], _ matches: (ArraySlice<String>) -> Bool) -> Bool {
        var rest = words[...]
        while !matches(rest) {
            guard let lead = leads.first(where: rest.starts(with:)) else { return false }
            rest = rest.dropFirst(lead.count)
        }
        return true
    }

    /// What follows the name, with the spellings that recognition gives it.
    private static func name(in words: ArraySlice<String>) -> ArraySlice<String>? {
        let words = ["the", "this", "your"].contains(words.first ?? "") ? words.dropFirst() : words
        guard let first = words.first else { return nil }
        if ["voicemode", "voicemail"].contains(first) { return words.dropFirst() }
        guard ["voice", "boys"].contains(first), let second = words.dropFirst().first,
            ["mode", "mod", "mood", "moved"].contains(second)
        else { return nil }
        return words.dropFirst(2)
    }

    private static let verbs = [
        "stop", "end", "exit", "quit", "close", "leave", "cancel", "disable", "turn off", "switch off", "shut off",
        "shut down",
    ].map { $0.components(separatedBy: " ") }
    private static let leads =
        UserOrder.leads.filter { !["say", "press", "hit"].contains($0.joined()) }
        + [
            "no", "stop", "and", "then", "that's it", "that's all", "that's enough", "i'm done", "we're done", "thanks",
            "thank you", "it's fine", "enough", "pocketshell", "pocket shell", "claude", "can we", "could we",
            "shall we",
            "we can", "i would like to", "i would like you to", "i need to", "i wanna", "let me", "let us", "time to",
        ].map { $0.components(separatedBy: " ") }
    private static let endings: Set<String> = [
        "please", "now", "thanks", "thank", "you", "okay", "ok", "for", "then", "uh", "um", "right",
    ]
    private static let offers = ["should i", "shall i", "do you want me to", "do you want to", "want me to"].map {
        $0.components(separatedBy: " ")
    }
    private static let goodbyes: Set<String> = [
        "bye", "goodbye", "good", "see", "talk", "later", "i", "i'm", "i'll", "i've", "we", "we're", "gotta", "have",
        "that's", "because", "until",
    ]
    private static let topics: Set<String> = [
        "work", "works", "working", "broken", "bug", "command", "phrase", "say", "says", "said", "nothing", "mean",
        "no",
        "not", "wait",
    ]
    private static let openings: Set<String> = [
        "to", "not", "never", "when", "if", "the", "a", "called", "like", "or", "than",
    ]
    private static let reports: Set<String> = ["say", "says", "said", "saying", "asked", "told", "tell", "when", "if"]
}
