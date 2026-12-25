import Testing
import VTKit

@testable import TerminalUI

struct TerminalURLTests {
    @Test func findsTheLinkUnderTheTouch() {
        let lines = ["see https://github.com/bl4ko/pocketshell for details"]
        #expect(
            TerminalURL.find(lines: lines, wrapped: [false], row: 0, column: 10)
                == "https://github.com/bl4ko/pocketshell")
    }

    @Test func ignoresPlainWords() {
        #expect(TerminalURL.find(lines: ["just some output"], wrapped: [false], row: 0, column: 2) == nil)
    }

    @Test func joinsAWrappedLink() {
        let lines = ["open https://example.com/a/very", "/long/path now"]
        let found = TerminalURL.find(lines: lines, wrapped: [false, true], row: 1, column: 2)
        #expect(found == "https://example.com/a/very/long/path")
    }

    @Test func dropsTrailingPunctuation() {
        #expect(TerminalURL.url(in: "see https://example.com/x.", offset: 12) == "https://example.com/x")
    }

    @Test func findsOnlyTheAddressInsidePunctuation() {
        let address = "https://example.org/wiki/Test_(live)?x=1&y=two#work"
        let prefix = "📎 [Report]("
        let text = prefix + address + ")."
        for offset in [prefix.count, prefix.count + 8, prefix.count + address.count - 1] {
            #expect(TerminalURL.url(in: text, offset: offset) == address)
        }
        for offset in [0, prefix.count - 1, prefix.count + address.count, text.count - 1] {
            #expect(TerminalURL.url(in: text, offset: offset) == nil)
        }
        #expect(TerminalURL.url(in: "https://example.org/wiki/Test_(live)", offset: 9)?.last == ")")
    }

    @Test func rejectsUnqualifiedNamesAndOtherSchemes() {
        for text in ["example.org", "user@example.org", "file:///test", "ssh://example.org", "https:///path"] {
            #expect(TerminalURL.url(in: text, offset: 3) == nil)
            #expect(TerminalURL.webURL(text) == nil)
        }
    }

    @Test func matchesOnlyTheUnderlinedTitlePairedWithAnAddress() {
        let terminal = VTTerminal(cols: 80, rows: 6)
        let address = "https://example.org/report"
        let title = "\u{1b}[4mRead the report\u{1b}[0m"
        let link = "(\u{1b}[4;34m\(address)\u{1b}[0m)"
        terminal.feed("  \(title) \(link)\r\n  \(title)\r\n  \(link)\r\n  \(title) unrelated\r\n  \(link)")
        terminal.updateScreen()
        func target(_ row: Int, _ col: Int) -> String? {
            TerminalURL.find(screen: terminal.screen, wrapped: [], row: row, column: col)?.absoluteString
        }
        #expect(target(0, 3) == address)
        #expect(target(1, 6) == address)
        #expect(target(2, 8) == address)
        #expect(target(2, 2) == nil)
        #expect(target(3, 5) == nil)
        #expect(target(4, 1) == nil)
    }

    @Test func aSoftWrappedAddressUsesTheTappedCellsInScrollback() {
        let terminal = VTTerminal(cols: 25, rows: 3)
        let address = "https://example.org/path?x=5&y=two#log"
        terminal.feed("\u{1b}[4m漢字\u{1b}[0m (\u{1b}[4m\(address)\u{1b}[0m)\r\nbody\r\nprompt")
        terminal.scroll(toRow: 0)
        terminal.updateScreen()
        let wrapped = (0..<terminal.rows).map { terminal.lineIsContinuation(row: $0, tag: .viewport) }
        for (row, column) in [(0, 0), (0, 6), (0, 24), (1, 3)] {
            #expect(
                TerminalURL.find(screen: terminal.screen, wrapped: wrapped, row: row, column: column)?.absoluteString
                    == address)
        }
    }

    @Test(arguments: [10, 11, 12])
    func titleOpensWhenTheSpaceOrParenthesisWraps(columns: Int) {
        let terminal = VTTerminal(cols: columns, rows: 6)
        let address = "https://example.org/report"
        terminal.feed("  \u{1b}[4mRead now\u{1b}[0m (\u{1b}[4m\(address)\u{1b}[0m)")
        terminal.updateScreen()
        let wrapped = (0..<terminal.rows).map { terminal.lineIsContinuation(row: $0, tag: .viewport) }
        #expect(
            TerminalURL.find(screen: terminal.screen, wrapped: wrapped, row: 0, column: 3)?.absoluteString == address)
    }

    @Test(arguments: [31, 32])
    func aMultiplexerCanRepaintOneAddressAsSeparateRows(columns: Int) {
        let terminal = VTTerminal(cols: columns, rows: 8)
        let first = "https://example.org/page"
        let last = "/report?q=abc#result"
        let rail = (1...8).map { "\u{1b}[\($0);4H│" }.joined()
        terminal.feed(
            rail + "\u{1b}[2;7H\u{1b}[4mReport\u{1b}[0m"
                + "\u{1b}[3;7H(\u{1b}[4;34m\(first)\u{1b}[4;5H\(last)\u{1b}[0m)"
                + "\u{1b}[6;7H(\u{1b}[4m\(first)\u{1b}[0m")
        terminal.updateScreen()
        for row in 1...3 {
            #expect(
                TerminalURL.find(screen: terminal.screen, wrapped: [], row: row, column: 10)?.absoluteString == first
                    + last)
        }
        #expect(TerminalURL.find(screen: terminal.screen, wrapped: [], row: 5, column: 10) == nil)
    }

    @Test(arguments: ["/more", "    /more"])
    func doesNotLaunchTheFirstFragmentOfAnAmbiguousAddress(_ continuation: String) {
        let terminal = VTTerminal(cols: 24, rows: 4)
        terminal.feed(
            "https://example.org/page\u{1b}[2;1H\(continuation)\u{1b}[3;1Hhttps://example.org/a\u{1b}[4;1Hnext")
        terminal.updateScreen()
        #expect(TerminalURL.find(screen: terminal.screen, wrapped: [], row: 0, column: 4) == nil)
        #expect(
            TerminalURL.find(screen: terminal.screen, wrapped: [], row: 2, column: 4)?.absoluteString
                == "https://example.org/a")
    }

    @Test func textInAnotherPaneDoesNotContinueTheAddress() {
        let terminal = VTTerminal(cols: 40, rows: 4)
        let address = "https://example.org/page"
        terminal.feed(address + "│\r\n\u{1b}[25G│  other pane\r\n\u{1b}[25G│\r\n\u{1b}[25G│")
        terminal.updateScreen()
        #expect(TerminalURL.find(screen: terminal.screen, wrapped: [], row: 0, column: 8)?.absoluteString == address)
    }

    @Test(arguments: [".", "?", ":", ",", ";", "!"])
    func punctuationAtTheEdgeCanBelongToAnAddress(_ punctuation: String) {
        let terminal = VTTerminal(cols: 25, rows: 4)
        terminal.feed("https://example.org/page\(punctuation)\u{1b}[2;1Hhtml")
        terminal.updateScreen()
        #expect(TerminalURL.find(screen: terminal.screen, wrapped: [], row: 0, column: 8) == nil)
    }

    @Test(arguments: [" ", "\r\n       "])
    func aTitleCanItselfBeInParentheses(_ separator: String) {
        let terminal = VTTerminal(cols: 50, rows: 4)
        let address = "https://example.org/report"
        terminal.feed("Fixed (\u{1b}[4m#12\u{1b}[0m\(separator)(\u{1b}[4m\(address)\u{1b}[0m))")
        terminal.updateScreen()
        #expect(TerminalURL.find(screen: terminal.screen, wrapped: [], row: 0, column: 8)?.absoluteString == address)
    }

    @Test func theClosingParenthesisCanWrapAlone() {
        let terminal = VTTerminal(cols: 25, rows: 4)
        let address = "https://example.org/page"
        terminal.feed("\u{1b}[4mReport\u{1b}[0m\r\n(\u{1b}[4m\(address)\u{1b}[0m\u{1b}[3;1H)")
        terminal.updateScreen()
        for row in 0...1 {
            #expect(
                TerminalURL.find(screen: terminal.screen, wrapped: [], row: row, column: 3)?.absoluteString == address)
        }
    }
}
