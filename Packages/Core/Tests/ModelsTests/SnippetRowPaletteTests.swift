import Testing

@testable import Models

@Test func contrastMatchesTheWCAGReferenceValues() throws {
    let white = try #require(RGBColor(hex: "ffffff"))
    #expect(try #require(RGBColor(hex: "000000")).contrast(with: white) == 21)
    #expect(abs(white.contrast(with: try #require(RGBColor(hex: "767676"))) - 4.54) < 0.01)
}

@Test(arguments: TerminalTheme.all)
func snippetRowTextIsReadable(theme: TerminalTheme) throws {
    let palette = SnippetRowPalette(theme: theme)
    func contrast(_ text: String, on background: String) throws -> Double {
        try #require(RGBColor(hex: text)).contrast(with: try #require(RGBColor(hex: background)))
    }
    let name = try contrast(palette.name, on: palette.background)
    let command = try contrast(palette.command, on: palette.background)
    let badge = try contrast(palette.badge, on: palette.badgeBackground)
    #expect(name >= 4.5)
    #expect(command >= 4.5)
    #expect(badge >= 4.5)
    #expect(name >= command * 1.4)
}
