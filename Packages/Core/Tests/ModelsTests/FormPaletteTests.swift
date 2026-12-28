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

@Test(arguments: TerminalTheme.all)
func pageNoteIsReadableAndUnlikeTheMainText(theme: TerminalTheme) throws {
    let palette = FormPalette(theme: theme)
    let light = theme.lightChrome
    let note = try contrast(palette.note, theme.appBackground)
    #expect(note >= 4.5)
    #expect(try contrast(light ? "000000" : "ffffff", theme.appBackground) >= note * 1.5)
    if light {
        let hint = try contrast(palette.hint, theme.appBackground)
        #expect(note >= hint * 1.5)
    }
}

@Test(arguments: TerminalTheme.all.filter(\.lightChrome))
func systemSecondaryIsTooFaintForAPageNoteInLightThemes(theme: TerminalTheme) throws {
    #expect(try contrast("858487", theme.appBackground) < 4.5)
    #expect(try contrast("7d7a7b", "f3f0ed") < 4.5)
}

@Test func darkThemesKeepTheSystemSecondaryForPageNotes() {
    let drawn = [
        "Default": "8d8d93", "Dracula": "9d9ea9", "Catppuccin Mocha": "9999a5", "Nord": "9fa2ad",
        "Gruvbox Dark": "9d9da3", "Solarized Dark": "8d9ea9", "Tokyo Night": "9798a2",
        "Tokyo Night Storm": "9b9dab", "Tokyo Night Moon": "9b9ba9",
    ]
    let dark = TerminalTheme.all.filter { !$0.lightChrome }
    #expect(Dictionary(uniqueKeysWithValues: dark.map { ($0.name, FormPalette(theme: $0).note) }) == drawn)
}
