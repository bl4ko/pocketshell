import Testing

@testable import Models

@Test func countLabelsUseTheSingularOnlyForOne() {
    #expect([0, 1, 2].map(CountLabel.windows) == ["0 windows", "1 window", "2 windows"])
    #expect([0, 1, 2].map(CountLabel.openTabs) == ["0 tabs open", "1 tab open", "2 tabs open"])
}
