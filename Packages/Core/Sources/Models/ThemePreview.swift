extension TerminalTheme {
    public var appBackground: String { lightChrome ? "F2F1EC" : background }
    public var appAccent: String { lightChrome ? "E8590C" : accentHex }
}

public struct ThemePreview: Equatable, Sendable {
    public static let edge = "8A8E93"

    public let lightApp: Bool
    public let appBackground: String
    public let appAccent: String
    public let terminalBackground: String
    public let terminalColors: [String]
    public let accessibilityLabel: String

    public init(theme: TerminalTheme) {
        lightApp = theme.lightChrome
        appBackground = theme.appBackground
        appAccent = theme.appAccent
        terminalBackground = theme.background
        terminalColors = Array(theme.ansi.prefix(8))
        accessibilityLabel = "\(theme.name), \(theme.lightChrome ? "light" : "dark") app"
    }
}
