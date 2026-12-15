import Foundation

public enum ComposerMessage {
    public static func sanitizeBracketedPaste(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value != 0x1b && $0.value != 0x9b })
    }

    public static func payload(_ text: String, bracketedPaste: Bool, submit: Bool = true) -> String {
        let normalized =
            text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.isEmpty else { return "" }
        let body = bracketedPaste ? "\u{1b}[200~\(sanitizeBracketedPaste(normalized))\u{1b}[201~" : normalized
        return submit ? body + "\r" : body
    }
}
