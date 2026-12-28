import Testing

@testable import Models

private func contrast(_ a: String, _ b: String) throws -> Double {
    try #require(RGBColor(hex: a)).contrast(with: try #require(RGBColor(hex: b)))
}

@Test(arguments: TerminalTheme.all)
func formHintIsReadableOnEveryRowAndUnlikeATypedValue(theme: TerminalTheme) throws {
    let palette = FormPalette(theme: theme)
    let light = theme.lightChrome
    for row in [palette.row] + (light ? FormPalette.lightSystemRows : FormPalette.darkSystemRows) {
        let hint = try contrast(palette.hint, row)
        let value = try contrast(light ? "000000" : "ffffff", row)
        #expect(hint >= 4.5, "\(row)")
        #expect(value >= hint * 1.5, "\(row)")
    }
}

@Test func systemPlaceholderIsTooFaintForAFormHint() throws {
    let onThemeRow = try contrast("545457", FormPalette(theme: .defaultTheme).row)
    let onSystemRow = try contrast("6b6a6d", "2c2b2e")
    #expect(onThemeRow < 4.5)
    #expect(onSystemRow < 4.5)
}

@Test(arguments: TerminalTheme.all)
func formHintIsReadableOnSettingsRowsWhereTheSystemPlaceholderIsNot(theme: TerminalTheme) throws {
    let hint = FormPalette(theme: theme).hint
    let settings = theme.lightChrome ? (row: "ffffff", placeholder: "bebdc0") : (row: "1c1b1e", placeholder: "616065")
    #expect(try contrast(hint, settings.row) >= 4.5)
    #expect(try contrast(settings.placeholder, settings.row) < 4.5)
}
