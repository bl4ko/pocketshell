public struct TabGroupPalette: Equatable, Sendable {
    public static let colors = ["E8590C", "2563EB", "7C3AED", "15803D", "DB2777", "0891B2"]
    public static let groupTint = 0.04
    public static let labelTint = 0.12

    public let color: String
    public let name: String

    let labelBackground: String

    public init(index: Int, theme: TerminalTheme) {
        color = Self.colors[index % Self.colors.count]
        let group = RGBColor.mixed(theme.appBackground, color, Self.groupTint)
        labelBackground = RGBColor.mixed(group, color, Self.labelTint)
        name = RGBColor.readable(color, on: [labelBackground], minimum: 4.5, darken: theme.lightChrome)
    }

    public static func heading(theme: TerminalTheme) -> String {
        RGBColor.readable(
            theme.lightChrome ? "8A8E93" : RGBColor.mixed(theme.background, theme.foreground, 0.55),
            on: [theme.appBackground], minimum: 4.5, darken: theme.lightChrome)
    }

    public static func shortName(_ name: String, limit: Int = 16) -> String {
        guard name.count > limit else { return name }
        let tail = (limit - 1) / 2
        return "\(name.prefix(limit - 1 - tail))…\(name.suffix(tail))"
    }
}
