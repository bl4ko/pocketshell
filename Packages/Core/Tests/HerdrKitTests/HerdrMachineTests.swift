import Foundation
import HerdrKit
import Models
import Testing

private let herdr = "PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH:$HOME/.local/bin\" herdr"
private let macbook = HerdrMachine(id: "m1a2b3", label: "macbook", target: "laptop.example")
private let buildbox = HerdrMachine(id: "b'2", label: "build box", target: "me@build:2222", session: "agents")

private func snapshot(workspace: String, label: String, status: String, focused: Bool = true) -> HerdrSnapshot {
    Herdr.parseSnapshot(
        """
        {"result":{"snapshot":{"version":"0.9.5","protocol":3,"focused_workspace_id":"w1","focused_tab_id":"w1:t1",
        "focused_pane_id":"w1:p1",
        "workspaces":[{"workspace_id":"w1","number":1,"label":"\(workspace)","agent_status":"\(status)","focused":\(focused)}],
        "agents":[{"agent":"claude","name":"\(label)","agent_status":"\(status)","focused":true,"pane_id":"w1:p1","tab_id":"w1:t1","workspace_id":"w1"}],
        "tabs":[{"tab_id":"w1:t1","workspace_id":"w1","label":"1","number":1}],
        "panes":[{"pane_id":"w1:p1","workspace_id":"w1","tab_id":"w1:t1","agent":"claude","agent_status":"\(status)","focused":true}]
        }}}
        """)!
}

private let localSnapshot = snapshot(workspace: "pocketshell", label: "local-agent", status: "working")
private let macbookSnapshot = snapshot(workspace: "olympus", label: "remote-agent", status: "blocked")

@Test func localCommandStringsStayByteIdentical() {
    #expect(Herdr.commandPrefix(session: .local("default")) == herdr)
    #expect(Herdr.attachCommand(session: .local("default")) == herdr)
    #expect(Herdr.attachCommand(session: .local("work")) == "\(herdr) --session 'work'")
    #expect(Herdr.snapshotCommand(session: .local("default")) == "\(herdr) api snapshot")
    #expect(Herdr.snapshotCommand(session: .local("work")) == "\(herdr) --session 'work' api snapshot")
    #expect(HerdrServer.local("work").key == "work")
}

@Test func machineCommandsRouteThroughTheMachineIDAndAttachWithRemote() {
    let machine = HerdrServer.machine(macbook)
    #expect(Herdr.commandPrefix(session: machine) == "\(herdr) --machine 'm1a2b3'")
    #expect(Herdr.snapshotCommand(session: machine) == "\(herdr) --machine 'm1a2b3' api snapshot")
    #expect(
        Herdr.focusAgentCommand(session: machine, paneID: "w1:p1", tabID: "w1:t1")
            == "\(herdr) --machine 'm1a2b3' agent focus 'w1:p1' || \(herdr) --machine 'm1a2b3' tab focus 'w1:t1'")
    #expect(
        Herdr.renameCommand(session: machine, target: .tab("w1:t1"), label: "api")
            == "\(herdr) --machine 'm1a2b3' tab rename 'w1:t1' 'api' 2>&1 || true")
    #expect(Herdr.attachCommand(session: machine) == "\(herdr) --remote 'laptop.example'")
    #expect(Herdr.commandPrefix(session: .machine(buildbox)) == "\(herdr) --machine 'b'\\''2'")
    #expect(
        Herdr.attachCommand(session: .machine(buildbox)) == "\(herdr) --remote 'me@build:2222' --session 'agents'")
    #expect(HerdrServer.machine(macbook).key == "machine:m1a2b3")
}

@Test func parsesEnabledSavedMachinesAndIgnoresUnknownFields() {
    let output = """
        [{"id":"m1a2b3","label":"macbook","target":"laptop.example","session":"default","enabled":true,"selected":false},
         {"id":"off1","label":"old","target":"old.lan","session":"default","enabled":false,"selected":false},
         {"id":"b'2","label":"build box","target":"me@build:2222","session":"agents","enabled":true,"future":{"x":1}}]
        """
    #expect(Herdr.listMachinesCommand() == "\(herdr) machine list --json")
    #expect(Herdr.parseMachines(output) == [macbook, buildbox])
    #expect(Herdr.parseMachines("not json").isEmpty)
    #expect(
        Herdr.parseMachines(#"[{"id":"x","target":"x.lan"}]"#) == [HerdrMachine(id: "x", label: "x", target: "x.lan")])
}

@Test func fleetListsEveryMachineInSidebarOrderAndKeysRowsByMachine() throws {
    let others = HerdrFleet.Others(
        machines: [macbook], snapshots: ["machine:m1a2b3": macbookSnapshot], unreachable: [])
    let fleet = HerdrFleet(
        hostName: "mac-mini", local: .local("default"), current: .local("default"), currentSnapshot: localSnapshot,
        others: others)

    #expect(fleet.members.map(\.title) == ["mac-mini", "macbook"])
    #expect(fleet.members.map(\.isCurrent) == [true, false])
    let local = try #require(fleet.members.first?.outline)
    let remote = try #require(fleet.members.last?.outline)
    #expect(local.panes.map(\.paneID) == ["w1:p1"])
    #expect(remote.panes.map(\.paneID) == ["w1:p1"])
    #expect(remote.workspaces.map(\.label) == ["olympus"])
    let rowIDs = fleet.members.map { $0.rowID("w1:p1") }
    #expect(Set(rowIDs).count == 2)

    let pending = fleet.needingInput
    #expect(pending.map(\.member.title) == ["macbook"])
    #expect(pending.map(\.pane.title) == ["remote-agent"])
    #expect(pending.first?.id == "machine:m1a2b3|w1:p1")

    let found = fleet.shown(showShells: false, query: "remote-agent")
    #expect(found.members.map(\.title) == ["macbook"])
    #expect(fleet.shown(showShells: false, query: "macbook").members.first?.outline == remote)
    #expect(fleet.shown(showShells: false, query: "nothing-like-this").isEmpty)
}

@Test func unreachableMachineLeavesTheLocalRowsIntact() {
    let others = HerdrFleet.Others(machines: [macbook, buildbox], snapshots: [:], unreachable: ["machine:m1a2b3"])
    let fleet = HerdrFleet(
        hostName: "mac-mini", local: .local("default"), current: .local("default"), currentSnapshot: localSnapshot,
        others: others)

    #expect(fleet.members.map(\.title) == ["mac-mini", "macbook", "build box"])
    #expect(fleet.members[0].outline == HerdrOutline(localSnapshot))
    #expect(fleet.members[1].unreachable)
    #expect(fleet.members[1].outline == nil)
    #expect(!fleet.members[2].unreachable)
    #expect(fleet.members[2].outline == nil)
    #expect(fleet.shown(showShells: true, query: "").members.count == 3)
}

@Test func machineTabMakesItsMachineCurrentAndListsLocalFromOthers() {
    let others = HerdrFleet.Others(
        machines: [macbook], snapshots: ["default": localSnapshot], unreachable: [])
    let fleet = HerdrFleet(
        hostName: "mac-mini", local: .local("default"), current: .machine(macbook), currentSnapshot: macbookSnapshot,
        others: others)

    #expect(fleet.members.map(\.title) == ["mac-mini", "macbook"])
    #expect(fleet.current?.server == .machine(macbook))
    #expect(fleet.members[0].outline == HerdrOutline(localSnapshot))
}

private actor Calls {
    var commands: [String] = []
    func add(_ command: String) { commands.append(command) }
}

@Test func loadOthersFetchesEveryOtherServerAndMarksSilentOnesUnreachable() async {
    let calls = Calls()
    let local = Herdr.snapshotCommand(session: .local("default"))
    let remote = Herdr.snapshotCommand(session: .machine(macbook))
    let others = await HerdrFleet.loadOthers(local: .local("default"), current: .machine(macbook)) { command in
        await calls.add(command)
        if command == Herdr.listMachinesCommand() {
            return
                #"[{"id":"m1a2b3","label":"macbook","target":"laptop.example","session":"default","enabled":true},"#
                + #"{"id":"b'2","label":"build box","target":"me@build:2222","session":"agents","enabled":true}]"#
        }
        if command == local {
            return #"{"result":{"snapshot":{"version":"0.9.5","protocol":3,"workspaces":[],"agents":[]}}}"#
        }
        return nil
    }

    #expect(others.machines == [macbook, buildbox])
    #expect(others.snapshots.keys.sorted() == ["default"])
    #expect(others.unreachable == ["machine:b'2"])
    #expect(!(await calls.commands).contains(remote))
}

@Test func theOwnServerStaysListedWhileTheMachineOnScreenDoesNotAnswer() {
    let others = HerdrFleet.Others(machines: [macbook], snapshots: ["default": localSnapshot], unreachable: [])
    let fleet = HerdrFleet(
        hostName: "mac-mini", local: "default", current: .machine(macbook), currentSnapshot: nil, others: others)

    #expect(fleet.current?.server == .machine(macbook))
    #expect(fleet.current?.outline == nil)
    #expect(fleet.members.first?.isCurrent == false)
    #expect(fleet.members.first?.outline?.panes.map(\.paneID) == ["w1:p1"])
}

@MainActor
@Test func machineZoomLedgerIsSeparateFromTheLocalSession() async {
    let suite = "herdr-machine-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let keeper = HerdrZoomKeeper(ledgerKey: "zoom", defaults: defaults)
    let split = """
        {"result":{"snapshot":{"version":"0.9.5","protocol":3,"focused_tab_id":"w1:t1","focused_pane_id":"w1:p1",
        "workspaces":[{"workspace_id":"w1","number":1,"label":"home","agent_status":"idle","focused":true}],
        "agents":[],
        "tabs":[{"tab_id":"w1:t1","workspace_id":"w1","label":"1","number":1}],
        "panes":[{"pane_id":"w1:p1","workspace_id":"w1","tab_id":"w1:t1","agent_status":"unknown","focused":true},
                 {"pane_id":"w1:p2","workspace_id":"w1","tab_id":"w1:t1","agent_status":"unknown","focused":false}],
        "layouts":[{"tab_id":"w1:t1","focused_pane_id":"w1:p1","zoomed":false,"panes":[{"pane_id":"w1:p1"},{"pane_id":"w1:p2"}]}]
        }}}
        """
    let calls = Calls()
    await keeper.setFocusMode(true, session: .machine(macbook)) { command in
        await calls.add(command)
        return command.hasSuffix("api snapshot") ? split : ""
    }
    let commands = await calls.commands

    #expect(keeper.owned(session: .machine(macbook)) == ["w1:t1"])
    #expect(keeper.owned(session: .local("default")).isEmpty)
    #expect(commands.first == "\(herdr) --machine 'm1a2b3' api snapshot")
    #expect(commands.last == "\(herdr) --machine 'm1a2b3' pane zoom 'w1:p1' --on")
}
