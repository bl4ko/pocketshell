import Foundation
import HerdrKit
import Models
import Testing

@Test func parsesRunningAndStoppedSessions() {
    let output = """
        {"sessions":[
          {"default":true,"name":"default","running":false,"session_dir":"/home/me/.config/herdr"},
          {"default":false,"name":"work","running":true,"socket_path":"/tmp/herdr.sock"}
        ]}
        """

    #expect(
        Herdr.parseSessions(output) == [
            HerdrSession(name: "default", isDefault: true, running: false),
            HerdrSession(name: "work", isDefault: false, running: true),
        ])
    #expect(Herdr.parseSessions("not json").isEmpty)
}

@Test func parsesSemanticAgentSnapshotAndIgnoresUnknownFields() throws {
    let output = """
        {"id":"cli:api:snapshot","result":{"type":"session_snapshot","snapshot":{
          "version":"0.8.0","protocol":19,"focused_workspace_id":"w1",
          "workspaces":[{"workspace_id":"w1","label":"PocketShell","focused":true,"agent_status":"blocked","number":1}],
          "agents":[{"terminal_id":"term_1","pane_id":"w1:p1","workspace_id":"w1","tab_id":"w1:t1","agent":"codex","display_agent":"Codex","title":"Needs approval","agent_status":"blocked","focused":true,"revision":2}],
          "panes":[],"tabs":[],"layouts":[]
        }}}
        """

    let snapshot = try #require(Herdr.parseSnapshot(output))
    #expect(snapshot.version == "0.8.0")
    #expect(snapshot.protocolVersion == 19)
    #expect(snapshot.focusedWorkspaceID == "w1")
    #expect(snapshot.workspaces.first?.label == "PocketShell")
    #expect(snapshot.agents.first?.status == .blocked)
    #expect(snapshot.agents.first?.displayAgent == "Codex")
}

@Test func mapsFutureAgentStatesToUnknown() throws {
    let output = """
        {"result":{"snapshot":{"version":"1.0","protocol":20,"workspaces":[],"agents":[
          {"pane_id":"w1:p1","workspace_id":"w1","tab_id":"w1:t1","agent_status":"paused","focused":false}
        ]}}}
        """

    #expect(try #require(Herdr.parseSnapshot(output)).agents.first?.status == .unknown)
}

@Test func buildsQuotedCommandsForDefaultAndNamedSessions() {
    #expect(
        Herdr.listSessionsCommand()
            == "PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH:$HOME/.local/bin\" herdr session list --json")
    #expect(Herdr.updateCommand().hasSuffix("herdr update"))
    #expect(Herdr.attachCommand(session: "default").hasSuffix("herdr"))
    #expect(Herdr.attachCommand(session: "client's work").hasSuffix("herdr --session 'client'\\''s work'"))
    #expect(
        Herdr.focusWorkspaceCommand(session: "work", workspaceID: "w'1")
            .hasSuffix("herdr --session 'work' workspace focus 'w'\\''1'"))
}

@Test func preparesProtocolMismatchWithoutStoppingLivePanes() {
    let client = #"{"version":"0.8.2","protocol":20,"binary":"/opt/herdr bin/herdr"}"#
    let handoffServer = #"{"running":true,"version":"0.8.0","protocol":19,"capabilities":{"live_handoff":true}}"#
    let newerServer = #"{"running":true,"version":"0.9.0","protocol":21,"capabilities":{"live_handoff":true}}"#
    let oldServer = #"{"running":true,"version":"0.7.0","protocol":18,"capabilities":{"live_handoff":false}}"#

    #expect(
        Herdr.compatibility(clientOutput: client, serverOutput: handoffServer, session: "default")
            == .liveHandoff(
                command:
                    "PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH:$HOME/.local/bin\" herdr server live-handoff --import-exe '/opt/herdr bin/herdr' --expected-protocol 20 --expected-version '0.8.2'"
            ))
    #expect(
        Herdr.compatibility(clientOutput: client, serverOutput: newerServer, session: "default")
            == .clientUpdateRequired(serverVersion: "0.9.0"))
    #expect(
        Herdr.compatibility(clientOutput: client, serverOutput: oldServer, session: "client's")
            == .restartRequired(command: "herdr session stop 'client'\\''s'"))
    #expect(Herdr.compatibility(clientOutput: client, serverOutput: "not json", session: "default") == .compatible)
}

@Test func buildsPushPluginInstallAndSessionLinkCommands() throws {
    let endpoint = try #require(URL(string: "https://push.example.test/"))
    let hostID = try #require(UUID(uuidString: "12345678-1234-1234-1234-123456789abc"))
    let commands = HerdrPushPlugin.installCommands(endpoint: endpoint, hostID: hostID, secret: "host-secret")

    #expect(commands.count == 4)
    #expect(commands.allSatisfy { $0.contains(HerdrPushPlugin.directory) })
    #expect(commands[3].contains("chmod 600"))
    #expect(
        HerdrPushPlugin.linkCommand(session: "default").hasSuffix(
            "herdr plugin link \"$HOME/.local/share/pocketshell/herdr-push\" --enabled"))
    #expect(
        HerdrPushPlugin.linkCommand(session: "client's")
            .contains("herdr --session 'client'\\''s' plugin link"))
}

@Test func parsesSnapshotTabsAndToleratesServersWithoutThem() throws {
    let output = """
        {"result":{"snapshot":{"version":"0.9.3","protocol":21,"workspaces":[],"agents":[],"tabs":[
          {"agent_status":"working","focused":false,"label":"security","number":35,"pane_count":1,"tab_id":"w1:t13","workspace_id":"w1"}
        ]}}}
        """

    #expect(
        try #require(Herdr.parseSnapshot(output)).tabs
            == [
                HerdrTab(
                    tabID: "w1:t13", workspaceID: "w1", label: "security", number: 35, status: .working, paneCount: 1)
            ])
    #expect(
        try #require(
            Herdr.parseSnapshot(
                #"{"result":{"snapshot":{"version":"0.8.0","protocol":19,"workspaces":[],"agents":[]}}}"#)
        ).tabs == nil)
    #expect(
        Herdr.focusTabCommand(session: "work", tabID: "w1:t13")
            .hasSuffix("herdr --session 'work' tab focus 'w1:t13'"))
}

@Test func findsTheSpokenTabByNearestName() {
    let tabs = ["security", "homeassistant", "infra", "infra-old", "bl4ko corp", "k9s"].enumerated().map {
        HerdrTab(tabID: "w1:t\($0.offset)", workspaceID: "w1", label: $0.element)
    }
    func match(_ spoken: String) -> String? { Herdr.tab(matching: spoken, in: tabs)?.label }

    #expect(match("Security.") == "security")
    #expect(match("home assistant") == "homeassistant")
    #expect(match("infra") == "infra")
    #expect(match("home") == "homeassistant")
    #expect(match("corp") == "bl4ko corp")
    #expect(match("securty") == "security")
    #expect(match("blako corp") == "bl4ko corp")
    #expect(match("weather") == nil)
    #expect(match("ho") == nil)
    #expect(match("") == nil)
}

private func snapshot(
    workspaces: [(id: String, number: Int)], tabs: [String]?,
    agents: [(tab: String, pane: String, status: String)], focused: String? = nil
) throws -> HerdrSnapshot {
    func workspace(of tab: String) -> String { String(tab.prefix { $0 != ":" }) }
    let workspaceJSON = workspaces.map {
        #"{"workspace_id":"\#($0.id)","number":\#($0.number),"label":"\#($0.id)","agent_status":"unknown","focused":false}"#
    }
    let agentJSON = agents.map {
        #"{"pane_id":"\#($0.pane)","workspace_id":"\#(workspace(of: $0.tab))","tab_id":"\#($0.tab)","agent_status":"\#($0.status)","focused":\#($0.pane == focused)}"#
    }
    let tabJSON = tabs.map { tabs in
        #","tabs":["#
            + tabs.map { #"{"tab_id":"\#($0)","workspace_id":"\#(workspace(of: $0))","label":"\#($0)"}"# }
            .joined(separator: ",") + "]"
    }
    let output =
        #"{"result":{"snapshot":{"version":"0.9.5","protocol":21,"workspaces":["#
        + workspaceJSON.joined(separator: ",") + #"],"agents":["# + agentJSON.joined(separator: ",") + "]"
        + (tabJSON ?? "") + "}}}"
    return try #require(Herdr.parseSnapshot(output))
}

@Test func walksAgentsWaitingForInputInWorkspaceTabAndPaneOrder() throws {
    var current = try snapshot(
        workspaces: [("w1", 2), ("w2", 1)], tabs: ["w1:t5", "w1:t2", "w2:t1"],
        agents: [
            ("w1:t2", "w1:p4", "blocked"), ("w1:t5", "w1:p9", "blocked"), ("w1:t5", "w1:p1", "working"),
            ("w1:t5", "w1:p2", "blocked"), ("w2:t1", "w2:p1", "blocked"), ("w2:t1", "w2:p3", "idle"),
        ], focused: "w2:p3")

    var visited: [String] = []
    for _ in 0..<5 {
        let next = try #require(Herdr.nextAgentNeedingInput(in: current))
        visited.append(next.paneID)
        current.agents = current.agents.map {
            var agent = $0
            agent.focused = agent.paneID == next.paneID
            return agent
        }
    }
    #expect(visited == ["w1:p9", "w1:p2", "w1:p4", "w2:p1", "w1:p9"])
}

@Test func startsFromTheFirstWaitingAgentWhenNoAgentHasFocus() throws {
    let ordered = try snapshot(
        workspaces: [("w1", 2), ("w2", 1)], tabs: ["w1:t1", "w2:t1"],
        agents: [("w1:t1", "w1:p1", "blocked"), ("w2:t1", "w2:p1", "blocked")])
    let withoutTabs = try snapshot(
        workspaces: [("w1", 1)], tabs: nil, agents: [("w1:t2", "w1:p5", "blocked"), ("w1:t1", "w1:p1", "blocked")])

    #expect(Herdr.nextAgentNeedingInput(in: ordered)?.paneID == "w2:p1")
    #expect(Herdr.nextAgentNeedingInput(in: withoutTabs)?.paneID == "w1:p5")
}

@Test func keepsTheFocusedAgentWhenItIsTheOnlyOneWaiting() throws {
    let lone = try snapshot(
        workspaces: [("w1", 1)], tabs: ["w1:t1"],
        agents: [("w1:t1", "w1:p1", "idle"), ("w1:t1", "w1:p2", "blocked")], focused: "w1:p2")

    #expect(Herdr.nextAgentNeedingInput(in: lone)?.paneID == "w1:p2")
}

@Test func findsNoAgentWhenNoneNeedsInput() throws {
    let busy = try snapshot(
        workspaces: [("w1", 1)], tabs: ["w1:t1"],
        agents: [("w1:t1", "w1:p1", "working"), ("w1:t1", "w1:p2", "idle"), ("w1:t1", "w1:p3", "done")],
        focused: "w1:p1")
    let empty = try snapshot(workspaces: [("w1", 1)], tabs: ["w1:t1"], agents: [])

    #expect(Herdr.nextAgentNeedingInput(in: busy) == nil)
    #expect(Herdr.nextAgentNeedingInput(in: empty) == nil)
}

@Test func focusesTheAgentPaneAndFallsBackToItsTab() {
    let herdr = "PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH:$HOME/.local/bin\" herdr"
    #expect(
        Herdr.focusAgentCommand(session: "work", paneID: "w1:p3", tabID: "w1:t1")
            == "\(herdr) --session 'work' agent focus 'w1:p3' || \(herdr) --session 'work' tab focus 'w1:t1'")
    #expect(
        Herdr.focusAgentCommand(session: "default", paneID: "w'1:p1", tabID: "w'1:t1")
            == "\(herdr) agent focus 'w'\\''1:p1' || \(herdr) tab focus 'w'\\''1:t1'")
}

@Test func findsTheFocusedPaneAndItsShellPID() {
    let snapshot = #"{"id":"cli","result":{"snapshot":{"focused_pane_id":"w1:p2","agents":[],"version":"0.9.5"}}}"#
    #expect(Herdr.parseFocusedPaneID(snapshot) == "w1:p2")
    #expect(Herdr.parseFocusedPaneID("{}") == nil)
    #expect(
        Herdr.paneShellPIDCommand(session: "work", paneID: "w1:p2")
            .hasSuffix(
                #"herdr --session 'work' pane process-info --pane 'w1:p2' | sed -n 's/.*"shell_pid":\([0-9][0-9]*\).*/\1/p'"#
            ))
}

#if os(macOS)
    @Test func extractsTheShellPIDFromProcessInfo() throws {
        let info =
            #"{"result":{"process_info":{"foreground_process_group_id":32455,"pane_id":"w1:p1","shell_pid":31704}}}"#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let command = Herdr.paneShellPIDCommand(session: "default", paneID: "w1:p1")
        let filter = try #require(command.range(of: " | ")).upperBound
        process.arguments = ["-c", "printf '%s\\n' '\(info)' | \(command[filter...])"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        while process.isRunning { usleep(10_000) }
        #expect(output == "31704\n")
    }
#endif

@Test func readsTheVisiblePaneWithStyles() {
    #expect(
        Herdr.paneReadCommand(session: "work", paneID: "w1:p2")
            .hasSuffix("herdr --session 'work' pane read 'w1:p2' --source visible --format ansi"))
}

#if os(macOS)
    @Test func deltaSnapshotCompressesAndSkipsUnchangedPayloads() throws {
        let fixtureURL = try #require(
            Bundle.module.url(forResource: "snapshot", withExtension: "json", subdirectory: "Fixtures"))
        let rawJSON = try String(contentsOf: fixtureURL, encoding: .utf8)
        let expected = try #require(Herdr.parseSnapshot(rawJSON))

        func runDelta(lastHash: String?) throws -> String {
            let cmd = Herdr.deltaSnapshotCommand(session: .local("default"), lastHash: lastHash)
            let fakeCmd = cmd.replacingOccurrences(
                of: Herdr.snapshotCommand(session: .local("default")),
                with: "cat '\(fixtureURL.path)'"
            )
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", fakeCmd]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            while process.isRunning { usleep(10_000) }
            return output
        }

        let firstOutput = try runDelta(lastHash: nil)
        #expect(firstOutput.utf8.count < rawJSON.utf8.count / 2)
        let firstDelta = try #require(Herdr.parseDeltaSnapshot(firstOutput))
        guard case .updated(let decoded, let hash) = firstDelta else {
            Issue.record("expected updated delta")
            return
        }
        #expect(decoded == expected)
        #expect(hash != nil)

        let secondOutput = try runDelta(lastHash: hash)
        #expect(secondOutput.utf8.count < 20)
        #expect(Herdr.parseDeltaSnapshot(secondOutput) == .unchanged)
    }
#endif

@Test func loadOthersDeltaReusesCachedMachinesAndUnchangedSnapshots() async throws {
    let mac = HerdrMachine(id: "m1", label: "macbook", target: "mac.local", session: "default", enabled: true)
    let snap = try #require(
        Herdr.parseSnapshot(#"{"result":{"snapshot":{"version":"1","protocol":3,"workspaces":[],"agents":[]}}}"#))
    let prev = HerdrFleet.Others(machines: [mac], snapshots: ["machine:m1": snap], unreachable: [])
    actor Tracker {
        var listed = false
        func markListed() { listed = true }
    }
    let tracker = Tracker()
    let result = await HerdrFleet.loadOthersDelta(
        local: .local("default"),
        current: .local("default"),
        cachedMachines: [mac],
        previous: prev,
        hashes: ["machine:m1": "123-45"]
    ) { command in
        if command == Herdr.listMachinesCommand() { await tracker.markListed() }
        return "@@same@@\n"
    }
    #expect(!(await tracker.listed))
    #expect(result.others.snapshots["machine:m1"] == snap)
    #expect(result.hashes["machine:m1"] == "123-45")
}

@Test func gunzipRejectsMalformedHeaderFieldsWithoutCrashing() {
    func parseGZ(_ payload: Data) -> Herdr.DeltaSnapshot? {
        Herdr.parseDeltaSnapshot("@@hash:1-1@@\n@@gz@@\n\(payload.base64EncodedString())")
    }

    var fextraOverflow = Data([0x1f, 0x8b, 0x08, 0x04 | 0x08, 0, 0, 0, 0, 0, 0, 0xff, 0xff])
    fextraOverflow.append(Data(repeating: 0, count: 10))
    #expect(parseGZ(fextraOverflow) == nil)

    var unterminatedName = Data([0x1f, 0x8b, 0x08, 0x08, 0, 0, 0, 0, 0, 0])
    unterminatedName.append(Data(repeating: 0x41, count: 12))
    #expect(parseGZ(unterminatedName) == nil)

    var unterminatedComment = Data([0x1f, 0x8b, 0x08, 0x10, 0, 0, 0, 0, 0, 0])
    unterminatedComment.append(Data(repeating: 0x42, count: 12))
    #expect(parseGZ(unterminatedComment) == nil)

    var truncatedCRC = Data([0x1f, 0x8b, 0x08, 0x02, 0, 0, 0, 0, 0, 0])
    truncatedCRC.append(Data(repeating: 0, count: 9))
    #expect(parseGZ(truncatedCRC) == nil)
}
