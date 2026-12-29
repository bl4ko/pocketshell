import Foundation

/// Whether a phrase stops in the middle of a sentence. Recognition also ends "clear the." with a full stop.
enum OpenThought {
    static func isOpen(_ phrase: String) -> Bool {
        let text = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("?") { return false }
        if ["...", "…", ",", "-"].contains(where: text.hasSuffix) { return true }
        let words = ConfirmationGate.words(text)
        return words.last.map(endings.contains) == true || words.suffix(2) == ["and", "then"]
    }

    /// Words that need another word after them.
    private static let endings: Set<String> = [
        "the", "a", "an", "my", "your", "our", "their", "and", "or", "but", "so", "because", "if", "while", "than",
        "of", "to", "for", "from", "with", "into", "uh", "um",
    ]
}
