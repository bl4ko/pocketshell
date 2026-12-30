import Foundation
import HerdrKit
import Testing

extension HerdrViewport {
    fileprivate func matches(paneText: String, screen: String, columns: Int) -> Bool {
        var previous: Comparison?
        return matches(paneText: paneText, screen: screen, columns: columns, previous: &previous)
    }

    fileprivate func matches(paneText: String, screen: String, columns: Int, previous: inout Comparison?) -> Bool {
        let rows = screen.split(separator: "\n", omittingEmptySubsequences: false)
        return matches(paneText: paneText, size: (columns, rows.count), previous: &previous) { row, range in
            String(rows[row].dropFirst(range.lowerBound).prefix(range.count))
        }
    }
}

private func viewportSnapshot() throws -> HerdrSnapshot {
    let json = """
        {"result":{"snapshot":{"version":"0.9.5","protocol":3,"focused_workspace_id":"w1","focused_tab_id":"w1:t2",
         "focused_pane_id":"w1:p2","workspaces":[],"agents":[],"panes":[
           {"pane_id":"w1:p2","tab_id":"w1:t2","workspace_id":"w1","agent_status":"idle","focused":true}],
         "layouts":[{"tab_id":"w1:t2","focused_pane_id":"w1:p2","zoomed":false,
           "area":{"x":0,"y":0,"width":40,"height":3},"panes":[
             {"pane_id":"w1:p2","rect":{"x":0,"y":0,"width":40,"height":3}}]}]}}}
        """
    return try #require(Herdr.parseSnapshot(json))
}

@Test func serverFocusAloneCannotConfirmThePhoneView() throws {
    let snapshot = try viewportSnapshot()
    #expect(HerdrViewport(snapshot, target: .pane("w1:p1")) == nil)
    #expect(HerdrViewport(snapshot, target: .tab("w1:t1")) == nil)
    #expect(HerdrViewport(snapshot, target: .workspace("w2")) == nil)
    let view = try #require(HerdrViewport(snapshot, target: .pane("w1:p2")))
    let text = "› Ask Codex to do anything\n  Local\n  1s elapsed"
    #expect(!view.matches(paneText: text, screen: "   │ Claude Code\n   │❯\n   │ Local\n   │", columns: 44))
    #expect(!view.matches(paneText: text, screen: text, columns: 38))
    #expect(!view.matches(paneText: " ─────\n \n", screen: "  \n  \n  ", columns: 40))
    let phone = "1 ○│   1    2    +\n   │› Ask Codex to do anything\n   │  Local\n   │  2s elapsed"
    var previous: HerdrViewport.Comparison?
    #expect(!view.matches(paneText: text, screen: phone, columns: 44, previous: &previous))
    let updated = text.replacingOccurrences(of: "1s", with: "3s")
    let redrawn = phone.replacingOccurrences(of: "2s", with: "4s")
    #expect(view.matches(paneText: updated, screen: redrawn, columns: 44, previous: &previous))
    #expect(view.matches(paneText: text, screen: "work\n2\n" + text, columns: 40))
}

@Test func aDesktopSizedTerminalInsideAPhoneSizedLayoutIsNotReady() throws {
    var snapshot = try viewportSnapshot()
    let phone = "1 ○│   1    2    +\n   │New session\n   │\n   │sh-3.2$"
    let pane = "New session\n" + String(repeating: " ", count: 190) + "Centered\nsh-3.2$"
    let view = try #require(HerdrViewport(snapshot))
    #expect(!view.matches(paneText: pane, screen: phone, columns: 44))
    snapshot.panes?[0].scroll = HerdrScroll(offsetFromBottom: 0, maxOffsetFromBottom: 0, viewportRows: 68)
    let wrongHeight = try #require(HerdrViewport(snapshot))
    #expect(!wrongHeight.matches(paneText: "New session\nsh-3.2$", screen: phone, columns: 44))
}

@Test func oneRowOfScrollbackStillIsntTheLiveInput() throws {
    let view = try #require(HerdrViewport(viewportSnapshot()))
    let live = "Second line\nThird line\n› Ask Codex to do anything"
    let stale = "   │ tabs\n   │First line\n   │Second line\n   │Third line"
    #expect(!view.matches(paneText: live, screen: stale, columns: 44))
}

@Test func sharedPromptsAndFootersCannotHideTheWrongSession() throws {
    let view = try #require(HerdrViewport(viewportSnapshot()))
    let footer = "\n› Ask Codex to do anything\n100% context left"
    var previous: HerdrViewport.Comparison?
    for title in ["New session", "New session", "New session updated"] {
        #expect(
            !view.matches(paneText: title + footer, screen: "Old session" + footer, columns: 40, previous: &previous))
    }
    #expect(!view.matches(paneText: "› Ask Codex" + footer, screen: "› Ask Codex about it" + footer, columns: 40))
    #expect(!view.matches(paneText: footer, screen: "Previous reply" + footer, columns: 40))
    #expect(!view.matches(paneText: "sh-3.2$", screen: "sh-3.2$ run tests\n\n", columns: 40))
}

@Test func paneAndLayoutMustAgreeAboutFocus() throws {
    var snapshot = try viewportSnapshot()
    snapshot.layouts?[0].focusedPaneID = "w1:p1"
    #expect(HerdrViewport(snapshot, target: .pane("w1:p2")) == nil)
}

@Test func matchingContentInAnotherPaneOrTheSidebarIsNotProof() throws {
    var snapshot = try viewportSnapshot()
    snapshot.layouts?[0].panes[0].rect?.width = 20
    snapshot.layouts?[0].panes[0].rect?.x = 20
    let view = try #require(HerdrViewport(snapshot))
    let wrong = " 23│ header\n   │old session         other\n   │\n   │"
    #expect(!view.matches(paneText: "old session", screen: wrong, columns: 44))
    #expect(!view.matches(paneText: "header", screen: wrong, columns: 44))
    #expect(view.matches(paneText: "other", screen: wrong, columns: 44))
    snapshot.layouts?[0].zoomed = true
    let zoomed = try #require(HerdrViewport(snapshot))
    #expect(!zoomed.matches(paneText: "old session", screen: wrong, columns: 44))
    #expect(zoomed.matches(paneText: "old session", screen: " 23│ header\n   │old session\n   │\n   │", columns: 44))
}

@Test func theWheelFallbackAvoidsTheSidebarAndNeverGuessesInASplit() throws {
    var snapshot = try viewportSnapshot()
    let view = try #require(HerdrViewport(snapshot))
    let cell = try #require(view.wheelCell(in: (84, 5)))
    #expect(cell.col == 64 && cell.row == 3)
    #expect(view.wheelCell(in: (38, 5)) == nil)
    var other = try #require(snapshot.layouts?.first?.panes.first)
    other.paneID = "w1:p3"
    snapshot.layouts?[0].panes.append(other)
    #expect(try #require(HerdrViewport(snapshot)).wheelCell(in: (84, 5)) == nil)
}

@Test func scrollingUsesTheReportedSocketAndTheExactPaneWithoutTyping() throws {
    let saved = HerdrServer.machine(.init(id: "m1", label: "other", target: "other.test"))
    #expect(Herdr.scrollSocketProbe(session: saved) == nil)
    #expect(Herdr.scrollSocketProbe(session: .local("test"))?.contains("--session 'test' status server") == true)
    let status = #"{"running":true,"socket":"/home/user's config/session.sock"}"#
    let command = try #require(Herdr.scrollCommand(serverStatus: status, paneID: "w1:p2", offset: 0))
    #expect(command.contains(#""method":"pane.scroll","params":{"offset_from_bottom":0,"pane_id":"w1:p2"}"#))
    #expect(command.hasSuffix(#"nc -w 2 -U '/home/user'\''s config/session.sock'"#))
    #expect(Herdr.scrollCommand(serverStatus: "{}", paneID: "w1:p2", offset: 0) == nil)
    #expect(Herdr.scrollCommand(serverStatus: status, paneID: "w1:p2", offset: -1) == nil)
}
