public struct FormPalette: Equatable, Sendable {
    /// `secondarySystemGroupedBackground`: base, in a sheet, and in a sheet with Increase Contrast.
    static let darkSystemRows = ["1c1c1e", "2c2c2e", "363638"]
    static let lightSystemRows = ["ffffff"]

    public let row: String
    public let hint: String

    public init(theme: TerminalTheme) {
        let light = theme.lightChrome
        row = light ? "FFFFFF" : RGBColor.mixed(theme.background, theme.foreground, 0.08)
        hint = RGBColor.readable(
            light ? "5C6167" : RGBColor.mixed(theme.background, theme.foreground, 0.55),
            on: [row] + (light ? Self.lightSystemRows : Self.darkSystemRows), minimum: 4.5, darken: light)
    }
}
