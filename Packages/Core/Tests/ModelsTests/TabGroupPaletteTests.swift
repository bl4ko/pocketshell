import Testing

@testable import Models

private func contrast(_ a: String, _ b: String) throws -> Double {
    try #require(RGBColor(hex: a)).contrast(with: try #require(RGBColor(hex: b)))
}

@Test(arguments: TerminalTheme.all)
func tabGroupNamesAreReadableInEveryGroupColor(theme: TerminalTheme) throws {
    for index in TabGroupPalette.colors.indices {
        let palette = TabGroupPalette(index: index, theme: theme)
        let ratio = try contrast(palette.name, palette.labelBackground)
        #expect(ratio >= 4.5, "\(palette.color)")
    }
    let heading = try contrast(TabGroupPalette.heading(theme: theme), theme.appBackground)
    #expect(heading >= 4.5)
}

@Test func plainBlueIsTooDarkForATabGroupName() throws {
    let blue = TabGroupPalette(index: 1, theme: .defaultTheme)
    #expect(try contrast(blue.color, blue.labelBackground) < 4)
    #expect(blue.name != blue.color)
}

@Test func tabGroupColorsStartAgainAfterTheLastOne() {
    let count = TabGroupPalette.colors.count
    #expect(TabGroupPalette(index: count, theme: .defaultTheme) == TabGroupPalette(index: 0, theme: .defaultTheme))
}

@Test func longTabGroupNamesKeepTheirStartAndEnd() {
    #expect(TabGroupPalette.shortName("WORK_CREATED") == "WORK_CREATED")
    #expect(TabGroupPalette.shortName("SIXTEEN_LETTERS_") == "SIXTEEN_LETTERS_")
    let short = TabGroupPalette.shortName("CUSTOMER_PORTAL_STAGING_2")
    #expect(short == "CUSTOMER…AGING_2")
    #expect(short.count == 16)
}
