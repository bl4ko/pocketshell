import Testing

@testable import Models

private func contrast(_ a: String, _ b: String) throws -> Double {
    try #require(RGBColor(hex: a)).contrast(with: try #require(RGBColor(hex: b)))
}

@Test(arguments: TerminalTheme.all)
func themePreviewShowsTheAppAppearance(theme: TerminalTheme) throws {
    let preview = ThemePreview(theme: theme)
    let light = ["Pocketshell", "Pocketshell Light", "Tokyo Night Day"].contains(theme.name)
    #expect(preview.lightApp == light)
    #expect(preview.lightApp == theme.lightChrome)
    #expect(preview.accessibilityLabel == "\(theme.name), \(light ? "light" : "dark") app")
    #expect(preview.appBackground == theme.appBackground)
    #expect(preview.appAccent == theme.appAccent)
    #expect(preview.terminalBackground == theme.background)
    let onBlack = try contrast(preview.appBackground, "000000")
    let onWhite = try contrast(preview.appBackground, "ffffff")
    #expect((onBlack > onWhite) == light)
    let symbol = try contrast(preview.appAccent, preview.appBackground)
    #expect(symbol >= 3)
}

@Test(arguments: ["ffffff", "1c1c1e", "2c2c2e"])
func themePreviewEdgeIsVisibleOnEveryCard(card: String) throws {
    let edge = try contrast(ThemePreview.edge, card)
    #expect(edge >= 3)
}
