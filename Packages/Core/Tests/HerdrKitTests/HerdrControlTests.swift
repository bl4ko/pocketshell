import Foundation
import HerdrKit
import Testing

private let herdr = "PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH:$HOME/.local/bin\" herdr --session 'work'"

private func fixtureSnapshot() throws -> HerdrSnapshot {
    let url = try #require(Bundle.module.url(forResource: "snapshot", withExtension: "json", subdirectory: "Fixtures"))
    return try #require(Herdr.parseSnapshot(String(decoding: try Data(contentsOf: url), as: UTF8.self)))
}

@Test func outlinesWorkspacesTabsAndPanesFromARealSnapshot() throws {
    let outline = HerdrOutline(try fixtureSnapshot())

    #expect(outline.workspaces.map(\.label) == ["~", "api2", "repo"])
    #expect(outline.workspaces.map(\.status) == [.blocked, .idle, .done])
    #expect(outline.workspaces.map(\.isGitRepository) == [false, false, true])
    #expect(outline.focusedWorkspace?.workspaceID == "w1")
    let home = try #require(outline.workspaces.first)
    #expect(home.tabs.map(\.label) == ["1", "build"])
    #expect(home.tabs.map(\.focused) == [true, false])
    #expect(home.tabs.map(\.zoomed) == [true, false])
    #expect(home.tabs[0].status == .blocked)
    #expect(home.tabs[1].status == nil)

    let split = home.tabs[0].panes
    #expect(split.map(\.paneID) == ["w1:p1", "w1:p3"])
    #expect(split.map(\.title) == ["main", "reviewer"])
    #expect(split.map(\.detail) == ["claude · /Users/dev", "codex · /Users/dev"])
    #expect(split.map(\.status) == [.working, .blocked])
    #expect(split.map(\.focused) == [true, false])

    let shell = try #require(home.tabs[1].panes.first)
    #expect(shell.title == "dev")
    #expect(shell.status == nil)
    #expect(outline.workspaces[2].tabs.first?.panes.first.map { [$0.title, $0.detail] } == ["claude", "…/src/repo"])
    #expect(outline.needingInput.map(\.paneID) == ["w1:p3"])
    #expect(outline.focusedPane?.paneID == "w1:p1")
    #expect(outline.tab(containing: "w1:p3")?.tabID == "w1:t1")
}

@Test func newTabsUseTheFocusedPanesDirectoryAndOfferEachFolderOnce() throws {
    var snapshot = try fixtureSnapshot()
    snapshot.focusedPaneID = "w1:p3"
    snapshot.panes = snapshot.panes?.map { pane in
        var pane = pane
        if pane.paneID == "w1:p3" { pane.foregroundCwd = "/srv/my project" }
        return pane
    }
    let outline = HerdrOutline(snapshot)
    #expect(outline.focusedWorkspace?.workingDirectory == "/srv/my project")
    #expect(outline.workingDirectories == ["/Users/dev", "/srv/my project", "/tmp", "/Users/dev/src/repo"])
}

@Test func outlinesOlderSnapshotsWithoutPanesFromTheirAgents() throws {
    let output = """
        {"result":{"snapshot":{"version":"0.8.0","protocol":19,"focused_workspace_id":"w1",
          "workspaces":[{"workspace_id":"w1","label":"app","focused":true,"agent_status":"working","number":1}],
          "agents":[{"pane_id":"w1:p1","workspace_id":"w1","tab_id":"w1:t1","agent":"claude","agent_status":"working","focused":true}]
        }}}
        """
    let outline = HerdrOutline(try #require(Herdr.parseSnapshot(output)))

    #expect(outline.workspaces.first?.tabs.map(\.label) == ["t1"])
    #expect(outline.workspaces.first?.tabs.first?.panes.map(\.title) == ["claude"])
    #expect(outline.workspaces.first?.tabs.first?.status == .working)
    #expect(outline.focusedPaneID == "w1:p1")
}

@Test func focusesAgentsTabsAndPlainSplitPanesWithoutLeavingThemZoomed() throws {
    var snapshot = try fixtureSnapshot()

    #expect(
        Herdr.focusCommand(session: "work", paneID: "w1:p3", in: snapshot)
            == "\(herdr) agent focus 'w1:p3' || \(herdr) tab focus 'w1:t1'")
    #expect(Herdr.focusCommand(session: "work", paneID: "w1:p2", in: snapshot) == "\(herdr) tab focus 'w1:t2'")

    snapshot.agents.removeAll { $0.paneID == "w1:p3" }
    snapshot.panes = snapshot.panes?.map {
        var pane = $0
        if pane.paneID == "w1:p3" { pane.agent = nil }
        return pane
    }
    #expect(Herdr.focusCommand(session: "work", paneID: "w1:p3", in: snapshot) == "\(herdr) pane zoom 'w1:p3' --on")

    snapshot.layouts = snapshot.layouts?.map {
        var layout = $0
        layout.zoomed = false
        return layout
    }
    #expect(
        Herdr.focusCommand(session: "work", paneID: "w1:p3", in: snapshot)
            == "\(herdr) pane zoom 'w1:p3' --on && \(herdr) pane zoom 'w1:p3' --off")
    #expect(
        Herdr.focusCommand(session: "work", paneID: "w9:p1", in: snapshot)
            == "\(herdr) pane zoom 'w9:p1' --on && \(herdr) pane zoom 'w9:p1' --off")
}

@Test func zoomsOnlyTheFocusedPaneOfAnUnzoomedSplitAndUndoesItsOwnZoom() throws {
    var snapshot = try fixtureSnapshot()
    #expect(Herdr.zoomTarget(in: snapshot) == nil)
    #expect(
        Herdr.unzoomCommands(session: "work", tabIDs: ["w1:t1", "w2:t1"], in: snapshot)
            == ["\(herdr) pane zoom 'w1:p1' --off"])

    snapshot.layouts = snapshot.layouts?.map {
        var layout = $0
        layout.zoomed = false
        return layout
    }
    let target = try #require(Herdr.zoomTarget(in: snapshot))
    #expect(target.paneID == "w1:p1")
    #expect(target.tabID == "w1:t1")
    #expect(Herdr.unzoomCommands(session: "work", tabIDs: ["w1:t1"], in: snapshot).isEmpty)

    snapshot.focusedPaneID = "w1:p2"
    #expect(Herdr.zoomTarget(in: snapshot) == nil)

    snapshot.focusedPaneID = "w1:p1"
    snapshot.layouts = nil
    #expect(Herdr.zoomTarget(in: snapshot) == nil)
}

@Test func buildsFocusedCreateCommandsThatReportErrorsAsOutput() {
    #expect(
        Herdr.createCommand(session: "work", item: .tab(workspaceID: "w1"), label: " docs ", cwd: "/srv/my app")
            == "\(herdr) tab create --workspace 'w1' --cwd '/srv/my app' --label 'docs' --focus 2>&1 || true")
    #expect(
        Herdr.createCommand(
            session: "work", item: .split(paneID: "w1:p1", direction: .down), label: "ignored", cwd: "/srv")
            == "\(herdr) pane split 'w1:p1' --direction down --cwd '/srv' --focus 2>&1 || true")
    #expect(
        Herdr.createCommand(session: "work", item: .workspace, label: "", cwd: "")
            == "\(herdr) workspace create --focus 2>&1 || true")
    #expect(
        Herdr.createCommand(
            session: "work", item: .worktree(workspaceID: "w3"), label: "fix", cwd: "/srv", branch: "fix/it's")
            == "\(herdr) worktree create --workspace 'w3' --branch 'fix/it'\\''s' --label 'fix' --focus 2>&1 || true")
    #expect(
        Herdr.startAgentCommand(session: "work", name: "claude-2", kind: "claude", paneID: "w2:p2")
            == "\(herdr) agent start 'claude-2' --kind 'claude' --pane 'w2:p2' 2>&1 || true")
}

@Test func readsCreatedPanesAndHerdrErrorsFromCommandOutput() {
    let tab = """
        {"id":"cli:tab:create","result":{"root_pane":{"agent_status":"unknown","cwd":"/Users/dev","focused":false,"pane_id":"w1:p2","tab_id":"w1:t2","workspace_id":"w1"},"tab":{"label":"build","tab_id":"w1:t2","workspace_id":"w1"},"type":"tab_created"}}
        """
    let split = """
        {"id":"cli:pane:split","result":{"pane":{"agent_status":"unknown","pane_id":"w1:p3","tab_id":"w1:t1","workspace_id":"w1"},"type":"pane_info"}}
        """
    let blocked = """
        {"error":{"code":"agent_not_ready","message":"agent claude-1 is blocked during startup and is not ready for prompts"},"id":"cli:agent:start"}
        """
    let missing = #"{"error":{"code":"tab_not_found","message":"tab w1:t9 not found"},"id":"cli:tab:close"}"#

    #expect(Herdr.parseActionResult(tab + "\n") == .done(paneID: "w1:p2"))
    #expect(Herdr.parseActionResult(split) == .done(paneID: "w1:p3"))
    #expect(Herdr.parseActionResult(#"{"id":"cli:pane:close","result":{"type":"ok"}}"#) == .done(paneID: nil))
    #expect(Herdr.parseActionResult(missing) == .failed(code: "tab_not_found", message: "tab w1:t9 not found"))
    #expect(Herdr.agentStarted(Herdr.parseActionResult(blocked)))
    #expect(!Herdr.agentStarted(Herdr.parseActionResult(missing)))
    #expect(
        Herdr.parseActionResult("zsh: command not found: herdr\n")
            == .failed(code: "unreadable", message: "zsh: command not found: herdr"))
    #expect(Herdr.parseActionResult("") == .failed(code: "unreadable", message: "Herdr returned nothing."))
}

@Test func namesNewAgentsUniquelyWithinHerdrsNameRules() {
    #expect(Herdr.agentName(kind: "claude", taken: []) == "claude")
    #expect(Herdr.agentName(kind: "claude", taken: ["claude"]) == "claude-2")
    #expect(Herdr.agentName(kind: "claude", taken: ["claude", "claude-2", "codex"]) == "claude-3")
    #expect(Herdr.agentName(kind: "Qwen Code", taken: []) == "qwencode")
    #expect(Herdr.agentName(kind: "9x", taken: []) == "agent")
    #expect(Herdr.agentKinds.first == "claude")
}

@Test func renamesAndClosesWorkspacesTabsAndPanes() {
    #expect(
        Herdr.renameCommand(session: "work", target: .workspace("w1"), label: "api")
            == "\(herdr) workspace rename 'w1' 'api' 2>&1 || true")
    #expect(
        Herdr.renameCommand(session: "work", target: .tab("w1:t1"), label: "it's")
            == "\(herdr) tab rename 'w1:t1' 'it'\\''s' 2>&1 || true")
    #expect(
        Herdr.renameCommand(session: "work", target: .pane("w1:p1"), label: " ")
            == "\(herdr) pane rename 'w1:p1' --clear 2>&1 || true")
    #expect(
        Herdr.closeCommand(session: "work", target: .pane("w1:p3")) == "\(herdr) pane close 'w1:p3' 2>&1 || true")
    #expect(Herdr.closeCommand(session: "work", target: .tab("w1:t2")) == "\(herdr) tab close 'w1:t2' 2>&1 || true")
    #expect(
        Herdr.closeCommand(session: "work", target: .workspace("w2"))
            == "\(herdr) workspace close 'w2' 2>&1 || true")
}

@Test func resolvesTheSidebarToggleFromHerdrKeyConfig() {
    #expect(Herdr.sidebarToggleKeys(config: "") == [0x02, 0x62])
    #expect(
        Herdr.sidebarToggleKeys(
            config: """
                [keys]
                # prefix = "ctrl+q"
                prefix = "ctrl+a"   # tmux habit
                toggle_sidebar = "prefix+s"

                [[keys.command]]
                key = "prefix+alt+g"
                prefix = "f12"
                """) == [0x01, 0x73])
    #expect(Herdr.sidebarToggleKeys(config: "[keys]\nprefix = \"esc\"\n") == [0x1b, 0x62])
    #expect(Herdr.sidebarToggleKeys(config: "[keys]\ntoggle_sidebar = \"\"\n") == nil)
    #expect(Herdr.sidebarToggleKeys(config: "[keys]\ntoggle_sidebar = \"ctrl+alt+b\"\n") == nil)
    #expect(Herdr.sidebarToggleKeys(config: "[keys]\nprefix = \"f12\"\n") == nil)
    #expect(Herdr.sidebarToggleKeys(config: "[ui]\nprefix = \"ctrl+a\"\n") == [0x02, 0x62])
}

@Test func scrollingAPaneBackTakesWheelsFromTheSnapshotOffsetAndTheConfiguredStep() throws {
    let output = """
        {"id":"cli","result":{"snapshot":{"version":"0.9.5","protocol":22,"focused_pane_id":"w1:p2",\
        "workspaces":[],"agents":[],"panes":[{"pane_id":"w1:p2","workspace_id":"w1","tab_id":"w1:t1",\
        "agent_status":"unknown","focused":true,"scroll":{"offset_from_bottom":10,"max_offset_from_bottom":400,\
        "viewport_rows":30}},{"pane_id":"w1:p3","workspace_id":"w1","tab_id":"w1:t1","agent_status":"unknown",\
        "focused":false}]}}}
        """
    let panes = try #require(Herdr.parseSnapshot(output)?.panes)
    let scroll = try #require(panes[0].scroll)
    #expect(scroll == HerdrScroll(offsetFromBottom: 10, maxOffsetFromBottom: 400, viewportRows: 30))
    #expect(panes[1].scroll == nil)
    let bottom = try #require(scroll.wheels(to: 0, linesPerWheel: 3))
    #expect(!bottom.up && bottom.count == 4 && bottom.offset == 0)
    let top = try #require(scroll.wheels(to: 400, linesPerWheel: 3))
    #expect(top.up && top.count == 130 && top.offset == 400)
    #expect(scroll.wheels(to: 0, linesPerWheel: 0)?.count == 10)
    #expect(HerdrScroll(offsetFromBottom: 0, maxOffsetFromBottom: 0).wheels(to: 0, linesPerWheel: 3) == nil)

    #expect(Herdr.mouseScrollLines(config: "") == 3)
    #expect(Herdr.mouseScrollLines(config: "[ui]\n# mouse_scroll_lines = 9\nmouse_scroll_lines = 5 # fast\n") == 5)
    #expect(Herdr.mouseScrollLines(config: "[keys]\nmouse_scroll_lines = 7\n") == 3)
    #expect(Herdr.mouseScrollLines(config: "[ui]\nmouse_scroll_lines = 0\n") == 3)
}

@Test func voicePagesUseWholeWheelsAndStopAtTheActualEdges() throws {
    let scroll = HerdrScroll(offsetFromBottom: 80, maxOffsetFromBottom: 361)
    let down = try #require(scroll.wheels(to: 4, linesPerWheel: 5))
    #expect(!down.up && down.count == 16 && down.offset == 0)
    let up = try #require(scroll.wheels(to: 156, linesPerWheel: 3))
    #expect(up.up && up.count == 26 && up.offset == 158)
    #expect(scroll.wheels(to: 360, linesPerWheel: 3)?.offset == 361)
    #expect(scroll.wheels(to: 80, linesPerWheel: 3) == nil)
    #expect(scroll.wheels(to: 362, linesPerWheel: 3) == nil)
    #expect(scroll.wheels(to: -1, linesPerWheel: 3) == nil)
    let deep = HerdrScroll(offsetFromBottom: Int.max, maxOffsetFromBottom: Int.max)
    #expect(deep.wheels(to: 0, linesPerWheel: 1) == nil)
    #expect(deep.wheels(to: Int.max - 1, linesPerWheel: Int.max)?.offset == Int.max - 65535)
}

@Test func detectsTheExpandedSidebarOnlyOnHerdrsDesktopLayout() {
    let desktop = """
         spaces                  │  1 Z      build    +
                                 │┌ codex ─────────────────┐
        """
    let compact = """
        1 ●│  1 Z      build    +
        2 ○│┌ codex ──────────────┐
        """
    let mobile = """
         ● ~                        tab 1 · 1/2 │        ●
         ◉ 1 blocked · 1 working · 1 idle       │ switch
        """

    #expect(Herdr.sidebarExpanded(screen: desktop))
    #expect(!Herdr.sidebarExpanded(screen: compact))
    #expect(!Herdr.sidebarExpanded(screen: mobile))
    #expect(!Herdr.sidebarExpanded(screen: "spaces are fine in a shell"))
    #expect(!Herdr.sidebarExpanded(screen: ""))
}

@Test func searchKeepsAWholeWorkspaceWhenItsNameMatches() throws {
    let outline = HerdrOutline(try fixtureSnapshot())
    let found = outline.filtered(by: "API2")

    #expect(found.workspaces.map(\.workspaceID) == ["w2"])
    #expect(found.workspaces.first == outline.workspaces[1])
}

@Test func searchKeepsAWholeTabWhenItsNameMatches() throws {
    let found = HerdrOutline(try fixtureSnapshot()).filtered(by: "buil")

    #expect(found.workspaces.map(\.workspaceID) == ["w1"])
    #expect(found.workspaces.first?.tabs.map(\.tabID) == ["w1:t2"])
    #expect(found.panes.map(\.paneID) == ["w1:p2"])
}

@Test func searchKeepsOnlyMatchingPanesWithTheirTabAndWorkspace() throws {
    let outline = HerdrOutline(try fixtureSnapshot())

    let byName = outline.filtered(by: "reviewer")
    #expect(byName.workspaces.map(\.workspaceID) == ["w1"])
    #expect(byName.workspaces.first?.tabs.map(\.tabID) == ["w1:t1"])
    #expect(byName.panes.map(\.paneID) == ["w1:p3"])
    #expect(byName.needingInput.map(\.paneID) == ["w1:p3"])

    #expect(outline.filtered(by: "codex").panes.map(\.paneID) == ["w1:p3"])
    #expect(outline.filtered(by: "busy").panes.map(\.paneID) == ["w1:p1"])
    #expect(outline.filtered(by: "needs input").panes.map(\.paneID) == ["w1:p3"])
    #expect(outline.filtered(by: "src/repo").panes.map(\.paneID) == ["w3:p1"])
    #expect(outline.filtered(by: "/tmp").panes.map(\.paneID) == ["w2:p1"])
    #expect(outline.filtered(by: "claude").needingInput.isEmpty)
}

@Test func searchIgnoresCaseAndDiacritics() throws {
    let outline = HerdrOutline(try fixtureSnapshot())

    #expect(outline.filtered(by: "RÉVIEWER").panes.map(\.paneID) == ["w1:p3"])
    #expect(outline.filtered(by: "Bùild").panes.map(\.paneID) == ["w1:p2"])
}

@Test func searchWithoutMatchesIsEmptyAndABlankQueryKeepsEverything() throws {
    let outline = HerdrOutline(try fixtureSnapshot())

    let none = outline.filtered(by: "zzz-nothing")
    #expect(none.workspaces.isEmpty)
    #expect(none.needingInput.isEmpty)
    #expect(outline.filtered(by: "") == outline)
    #expect(outline.filtered(by: " \n ") == outline)
}

private func withoutAgents(_ snapshot: HerdrSnapshot, in paneIDs: Set<String>? = nil) -> HerdrSnapshot {
    var snapshot = snapshot
    let cleared = { (paneID: String) in paneIDs?.contains(paneID) ?? true }
    snapshot.agents.removeAll { cleared($0.paneID) }
    snapshot.panes = snapshot.panes?.map { pane in
        var pane = pane
        if cleared(pane.paneID) { pane.agent = nil }
        return pane
    }
    return snapshot
}

@Test func agentsOnlyDropsShellPanesAndTheTabsTheyLeaveEmpty() throws {
    let outline = HerdrOutline(try fixtureSnapshot())
    let agents = outline.agentsOnly()

    #expect(outline.hasAgents)
    #expect(agents.panes.map(\.paneID) == ["w1:p1", "w1:p3", "w2:p1", "w3:p1"])
    #expect(agents.workspaces.map(\.workspaceID) == ["w1", "w2", "w3"])
    #expect(agents.workspaces.first?.tabs.map(\.tabID) == ["w1:t1"])
    #expect(agents.needingInput == outline.needingInput)
    #expect(agents.focusedPaneID == outline.focusedPaneID)
}

@Test func agentsOnlyDropsWorkspacesWithoutAgentsAndShellsInsideAgentTabs() throws {
    let outline = HerdrOutline(withoutAgents(try fixtureSnapshot(), in: ["w1:p3", "w2:p1"]))
    let agents = outline.agentsOnly()

    #expect(agents.workspaces.map(\.workspaceID) == ["w1", "w3"])
    #expect(agents.workspaces.first?.tabs.map(\.tabID) == ["w1:t1"])
    #expect(agents.workspaces.first?.tabs.first?.panes.map(\.paneID) == ["w1:p1"])
    #expect(outline.tab(containing: "w1:p1")?.panes.count == 2)
}

@Test func agentsOnlyKeepsEveryPaneWhenNoPaneRunsAnAgent() throws {
    let outline = HerdrOutline(withoutAgents(try fixtureSnapshot()))

    #expect(!outline.hasAgents)
    #expect(outline.panes.count == 5)
    #expect(outline.agentsOnly() == outline)
}

@Test func searchAppliesOnTopOfTheAgentsOnlyView() throws {
    let agents = HerdrOutline(try fixtureSnapshot()).agentsOnly()

    #expect(agents.filtered(by: "build").workspaces.isEmpty)
    #expect(agents.filtered(by: "dev").panes.map(\.paneID) == ["w1:p1", "w1:p3", "w3:p1"])
    #expect(agents.filtered(by: "reviewer").panes.map(\.paneID) == ["w1:p3"])
    #expect(agents.filtered(by: "~").panes.map(\.paneID) == ["w1:p1", "w1:p3"])
}

private let titledSnapshot = """
    {"result":{"snapshot":{"version":"0.9.5","protocol":3,"focused_workspace_id":"w1","focused_tab_id":"w1:t1",
      "focused_pane_id":"w1:p1",
      "workspaces":[{"workspace_id":"w1","label":"github","focused":true,"agent_status":"done","number":1}],
      "agents":[
        {"pane_id":"w1:p1","workspace_id":"w1","tab_id":"w1:t1","agent":"claude","agent_status":"done",
         "focused":true,"cwd":"/Users/me/github","foreground_cwd":"/Users/me/github",
         "terminal_title":"✳ CPAMC","terminal_title_stripped":"CPAMC"},
        {"pane_id":"w1:p2","workspace_id":"w1","tab_id":"w1:t2","agent":"codex","agent_status":"idle",
         "focused":false,"cwd":"/Users/me/github","terminal_title":"⠋ QBIT-FIX | github"},
        {"pane_id":"w1:p3","workspace_id":"w1","tab_id":"w1:t3","agent":"claude","agent_status":"idle",
         "focused":false,"terminal_title":"✳ Claude Code","terminal_title_stripped":"Claude Code"},
        {"pane_id":"w1:p5","workspace_id":"w1","tab_id":"w1:t4","agent":"claude","agent_status":"working",
         "focused":false,"terminal_title_stripped":"Mini rack | shelf"}
      ],
      "tabs":[
        {"tab_id":"w1:t1","workspace_id":"w1","label":"cpamc","number":1,"agent_status":"done","pane_count":1},
        {"tab_id":"w1:t2","workspace_id":"w1","label":"2","number":2,"agent_status":"idle","pane_count":1},
        {"tab_id":"w1:t3","workspace_id":"w1","label":"3","number":3,"agent_status":"idle","pane_count":1},
        {"tab_id":"w1:t4","workspace_id":"w1","label":"print","number":4,"agent_status":"working","pane_count":2}
      ],
      "panes":[
        {"pane_id":"w1:p1","workspace_id":"w1","tab_id":"w1:t1","agent":"claude","agent_status":"done","focused":true,
         "cwd":"/Users/me/github"},
        {"pane_id":"w1:p2","workspace_id":"w1","tab_id":"w1:t2","agent":"codex","agent_status":"idle","focused":false,
         "cwd":"/Users/me/github"},
        {"pane_id":"w1:p3","workspace_id":"w1","tab_id":"w1:t3","agent":"claude","agent_status":"idle","focused":false,
         "cwd":"/Users/me/github"},
        {"pane_id":"w1:p4","workspace_id":"w1","tab_id":"w1:t4","agent_status":"unknown","focused":false,
         "cwd":"/Users/me/github","label":"logs"},
        {"pane_id":"w1:p5","workspace_id":"w1","tab_id":"w1:t4","agent":"claude","agent_status":"working",
         "focused":false,"cwd":"/Users/me/github"}
      ]
    }}}
    """

@Test func agentPanesAndSinglePaneTabsShowTheAgentSessionTitle() throws {
    let snapshot = try #require(Herdr.parseSnapshot(titledSnapshot))
    #expect(snapshot.agents.map(\.sessionTitle) == ["CPAMC", "QBIT-FIX", nil, "Mini rack | shelf"])
    let tabs = try #require(HerdrOutline(snapshot).workspaces.first?.tabs)

    #expect(tabs[0].panes[0].title == "CPAMC")
    #expect(tabs[0].panes[0].name == "claude")
    #expect(tabs[0].panes[0].detail == "claude · …/me/github")
    #expect(tabs[0].singlePaneRow?.title == "CPAMC")
    #expect(tabs[0].singlePaneRow?.detail == "claude · …/me/github")
    #expect(tabs[1].singlePaneRow?.title == "QBIT-FIX")
    #expect(tabs[1].singlePaneRow?.detail == "codex · …/me/github")
    #expect(tabs[2].singlePaneRow?.title == "claude")
    #expect(tabs[2].displayName == "Tab 3")
    #expect(tabs[0].displayName == "CPAMC")
    #expect(tabs[3].singlePaneRow == nil)
    #expect(tabs[3].panes.map(\.title) == ["logs", "Mini rack | shelf"])
    #expect(tabs[3].sessionTitle == nil)
    #expect(tabs.map(\.number) == [1, 2, 3, 4])
}

@Test func switcherSearchFindsAgentsByTheirSessionTitle() throws {
    let outline = HerdrOutline(try #require(Herdr.parseSnapshot(titledSnapshot)))
    #expect(outline.filtered(by: "cpamc").panes.map(\.paneID) == ["w1:p1"])
    #expect(outline.filtered(by: "shelf").panes.map(\.paneID) == ["w1:p5"])
    #expect(outline.filtered(by: "codex").panes.map(\.paneID) == ["w1:p2"])
}

@Test func namedTabsKeepTheirLabelUnderTheTitle() throws {
    var snapshot = try #require(Herdr.parseSnapshot(titledSnapshot))
    snapshot.tabs?[1].label = "infra"
    let tab = try #require(HerdrOutline(snapshot).workspaces.first?.tabs[1])
    #expect(tab.singlePaneRow?.title == "QBIT-FIX")
    #expect(tab.singlePaneRow?.detail == "infra · codex · …/me/github")
    snapshot.agents[1].terminalTitle = nil
    let untitled = try #require(HerdrOutline(snapshot).workspaces.first?.tabs[1])
    #expect(untitled.singlePaneRow?.title == "infra")
    #expect(untitled.singlePaneRow?.detail == "codex · …/me/github")
}
