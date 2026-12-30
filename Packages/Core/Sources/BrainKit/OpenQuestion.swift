import Foundation

/// Whether a phrase needs an answer, and whether the live voice's words can be one.
enum OpenQuestion {
    static func asks(_ phrase: String) -> Bool {
        guard !OpenThought.isOpen(phrase), !isGreeting(phrase) else { return false }
        let last = UserOrder.sentences(phrase).last { !isGreeting($0.clauses.joined().joined(separator: " ")) }
        guard let last, last.clauses.joined().count >= 2 else { return false }
        return last.isQuestion || last.clauses.contains(where: UserOrder.startsAsQuestion)
    }

    /// Only a greeting or a sound that the words were heard, also when nothing was said.
    static func isGreeting(_ text: String) -> Bool {
        // Digits count: "25." is an answer.
        var rest = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)[...]
        while !rest.isEmpty {
            guard let phrase = greetings.first(where: rest.starts(with:)) else { return false }
            rest = rest.dropFirst(phrase.count)
        }
        return true
    }

    private static let greetings: [[String]] = [
        "how can i help you today", "how can i help you", "how can i help", "what can i do for you", "good morning",
        "good afternoon",
        "good evening", "hi", "hello", "hey", "there", "again", "one moment", "one second", "just a moment",
        "just a second", "let me check", "let me see", "let me look", "got it", "okay", "ok", "alright", "sure", "mm",
        "mhm", "mmhm", "hm", "hmm", "uh", "huh", "um", "thanks", "thank you", "please",
    ].map { $0.components(separatedBy: " ") }
}
