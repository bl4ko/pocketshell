import Foundation

public enum ComposerMessage {
    public static func payload(_ text: String, bracketedPaste: Bool, submit: Bool = true) -> String {
        let normalized =
            text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.isEmpty else { return "" }
        let body = bracketedPaste ? "\u{1b}[200~\(normalized)\u{1b}[201~" : normalized
        return submit ? body + "\r" : body
    }
}
