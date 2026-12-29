import Foundation
import MonitorKit
import Testing

@testable import BrainKit

private let machineList =
    #"[{"id":"m1","label":"laptop","target":"laptop.test","session":"default","enabled":true},{"id":"m2","label":"studio","target":"studio.test","session":"default","enabled":true}]"#

private func snapshot(_ agents: [(program: String, title: String, status: String)]) -> String {
    let items = agents.enumerated().map { index, agent in
        #"{"agent":"\#(agent.program)","agent_status":"\#(agent.status)","focused":false,"pane_id":"w1:p\#(index + 1)","tab_id":"w1:t\#(index + 1)","workspace_id":"w1","terminal_title_stripped":"\#(agent.title)"}"#
    }
    let tabs = agents.indices.map {
        #"{"tab_id":"w1:t\#($0 + 1)","workspace_id":"w1","label":"\#($0 + 1)","number":\#($0 + 1),"focused":false}"#
    }
    return
        #"{"result":{"snapshot":{"version":"0.9.5","protocol":22,"workspaces":[],"agents":[\#(items.joined(separator: ","))],"tabs":[\#(tabs.joined(separator: ","))]}}}"#
}

private final class Machines: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var answers: [String: String?]

    init(_ answers: [String: String?]) { self.answers = answers }

    var commands: [String] { lock.withLock { log } }

    func set(_ machine: String, _ answer: String?) { lock.withLock { answers[machine] = .some(answer) } }

    func exec(_ command: String) -> String? {
        lock.withLock {
            log.append(command)
            if command.contains("machine list") { return machineList }
            return answers.first { command.contains("--machine '\($0.key)'") }?.value
        }
    }
}

@MainActor
private final class OtherRig {
    let machines: Machines
    var commands: [String] = []
    private(set) var box: AgentToolbox!

    init(_ answers: [String: String?]) async throws {
        let machines = Machines(answers)
        self.machines = machines
        let list = try fixture("list-agents.txt")
        box = AgentToolbox(
            io: .init(
                exec: { [weak self] command in
                    if command.contains("list-panes") { return list }
                    self?.commands.append(command)
                    return command.contains("--machine 'm1'") ? "╭──╮\n│ Fixed the header. │\n╰──╯\n\n❯ \n" : ""
                },
                focus: { _ in true }, sleep: { _ in try? await Task.sleep(for: .milliseconds(100)) },
                machines: { machines.exec($0) }))
        await box.listAgents()
        try #require(await eventually(.seconds(60)) { self.box.others.isLoaded })
        commands = []
    }

    func call(_ name: String, _ arguments: String) async -> String {
        await box.call(ToolCall(id: "c", name: name, arguments: arguments))
    }
}

private let laptop = snapshot([
    ("claude", "Fix the header", "done"), ("codex", "Plan garden beds", "working"), ("agy", "", "idle"),
])

@MainActor
@Test func agentsOnSavedMachinesAndOtherProgramsAreInTheNote() async throws {
    let rig = try await OtherRig(["m1": laptop, "m2": nil])
    let note = try #require(rig.box.snapshot)
    #expect(note.contains("on this host: Gemini deploy (idle)"), "a program the app cannot drive is still open")
    #expect(note.contains("on laptop: Claude Fix the header (done, not looked at yet); Codex Plan garden beds (busy)"))
    #expect(note.contains("Agy (idle)"))
    #expect(note.contains("studio does not answer, its agents are unknown"))
    let first = note
    await rig.box.listAgents()
    #expect(rig.box.snapshot == first, "an unchanged list must not add a new note")
    #expect(!rig.box.agents.contains { $0.title == "Fix the header" }, "orders reach only agents the app can drive")
}

@MainActor
@Test func theAgentListWaitsForTheMachinesAndMarksWhatTheUserHasNotSeen() async throws {
    let rig = try await OtherRig(["m1": laptop, "m2": nil])
    rig.machines.set("m2", snapshot([("claude", "Sort the photos", "blocked")]))
    let result = await rig.call("list_agents", "{}")
    #expect(result.contains(#""agent":"Claude Fix the header""#))
    #expect(result.contains("done, not looked at yet"))
    #expect(result.contains(#""agent":"Claude Sort the photos""#), "asking again asks the machines again")
    #expect(!result.contains("machines_without_answer"))
}

@MainActor
@Test func anAgentOnAnotherMachineIsReadButNeverDriven() async throws {
    let rig = try await OtherRig(["m1": laptop, "m2": nil])
    let answer = await rig.call("read_answer", #"{"agent":"Claude Fix the header"}"#)
    #expect(answer.contains("Fixed the header."))
    #expect(answer.contains(#""source":"host""#))
    #expect(!answer.contains("│"))
    try #require(rig.commands.count == 1)
    #expect(rig.commands[0].contains("--machine 'm1' pane read 'w1:p1'"))
    rig.box.spokenTurns = ["close claude fix the header", "tell claude fix the header to run the tests"]
    for (tool, arguments) in [
        ("send_prompt", #"{"agent":"Claude Fix the header","text":"Run the tests"}"#),
        ("close_agent", #"{"agent":"Fix the header"}"#), ("focus_agent", #"{"agent":"Fix the header"}"#),
        ("send_key", #"{"agent":"the claude on laptop","key":"esc"}"#),
        ("answer_question", #"{"agent":"Fix the header","option":"1"}"#),
    ] {
        let result = await rig.call(tool, arguments)
        #expect(result.contains("Nothing was done"), "\(tool): \(result)")
    }
    #expect(rig.commands.count == 1, "nothing reached any agent, also not one on this host")
    #expect(rig.box.gate.pending == nil)
}

@MainActor
@Test func aSessionToolNeverActsOnATabHereThatOnlySharesAWordWithARemoteAgent() async throws {
    let list = try fixture("list-agents.txt")
    var commands: [String] = []
    var typed: [String] = []
    var closed: [String] = []
    var tabs = [AppTab(id: "t1", label: "header", backend: .shell)]
    let machines = Machines(["m1": laptop, "m2": nil])
    let box = AgentToolbox(
        io: .init(
            exec: { command in
                if command.contains("list-panes") { return list }
                commands.append(command)
                return "Fixed the header."
            }, focus: { _ in true }, machines: { machines.exec($0) }))
    box.sessions = SessionToolbox(
        io: .init(
            exec: { _ in "" }, tabs: { tabs }, screen: { _ in "$ " },
            type: { _, text in
                typed.append(text)
                return true
            },
            closeTab: { id in
                closed.append(id)
                return true
            }))
    await box.listAgents()
    try #require(await eventually(.seconds(60)) { box.others.agents.count > 1 })
    commands = []
    func call(_ name: String, _ arguments: String) async -> String {
        await box.call(ToolCall(id: "c", name: name, arguments: arguments))
    }
    #expect(await call("close", #"{"target":"Claude Fix the header"}"#).contains("Nothing was done"))
    #expect(await call("send_text", #"{"target":"Fix the header","text":"ls"}"#).contains("Nothing was done"))
    #expect(box.gate.pending == nil && typed.isEmpty && closed.isEmpty && commands.isEmpty)
    for target in ["Claude header on studio", "header on laptop", "Claude Fix the header on laptop"] {
        let result = await call("close", AgentToolbox.json(["target": target]))
        #expect(result.contains("Nothing was done") || result.contains("Which one?"), "\(target): \(result)")
    }
    #expect(box.gate.pending == nil && closed.isEmpty)
    #expect(await call("read_screen", #"{"target":"Claude Fix the header"}"#).contains("Fixed the header."))
    #expect(commands.count == 1 && commands[0].contains("--machine 'm1' pane read"))
    tabs[0].label = "laptop"
    #expect(await call("read_screen", #"{"target":"the laptop tab"}"#).contains("$"), "a tab attached to that machine")
    #expect(await call("close", #"{"target":"Claude header on laptop"}"#).contains("Nothing was done"))
    tabs[0].label = "Plan garden beds"
    let here = await call("read_screen", #"{"target":"Plan garden beds"}"#)
    #expect(here.contains("$"), "a tab here has that name")
    #expect(commands.filter { $0.contains("--machine") }.count == 1)
}

@MainActor
@Test func aNameOnThisHostStillMeansTheAgentOnThisHost() async throws {
    let rig = try await OtherRig(["m1": laptop, "m2": nil])
    let local = try #require(rig.box.agents.first { $0.kind == .codex })
    #expect(rig.box.others.resolve(local.spokenName, against: rig.box.agents) == .none)
    #expect(rig.box.others.resolve("codex", against: rig.box.agents) == .none)
    #expect(rig.box.others.resolve(nil, against: rig.box.agents) == .none)
    var twin = local
    twin.title = "Fix the header"
    guard case .ambiguous(let names) = rig.box.others.resolve("fix the header", against: [twin]) else {
        Issue.record("the same title in two places needs a question")
        return
    }
    #expect(names == ["Codex Fix the header on this host", "Claude Fix the header on laptop"])
}

@MainActor
@Test func aRemoteNameNeverReachesALocalAgentWhenItsMachineIsSilentOrItsTitleChanged() async throws {
    let rig = try await OtherRig(["m1": laptop, "m2": nil])
    func refused(_ name: String) async -> Bool {
        rig.box.spokenTurns = ["run the tests"]
        let result = await rig.call("send_prompt", AgentToolbox.json(["agent": name, "text": "run the tests"]))
        return result.contains("Nothing was done") && rig.commands.isEmpty && rig.box.gate.pending == nil
    }
    #expect(await refused("Claude on studio"), "a machine that never answered")
    #expect(await refused("Claude Sort the photos"), "an unknown name while a machine is silent")

    rig.machines.set("m1", snapshot([("claude", "Ship the footer", "idle"), ("codex", "Plan garden beds", "idle")]))
    _ = await rig.call("list_agents", "{}")
    #expect(rig.box.others.agents.contains { $0.label == "Ship the footer" })
    rig.commands = []
    #expect(await refused("Claude Fix the header"), "the title it had before")
    #expect(await rig.call("read_answer", #"{"agent":"Claude Fix the header"}"#).contains("Claude Ship the footer"))

    rig.machines.set("m1", nil)
    _ = await rig.call("list_agents", "{}")
    rig.commands = []
    #expect(rig.box.others.unreachable == ["laptop", "studio"])
    for name in ["Claude Ship the footer", "Claude Fix the header", "Claude on laptop", "Codex Plan garden beds"] {
        #expect(await refused(name), "\(name)")
    }
    let local = try #require(rig.box.agents.first { $0.kind == .claude })
    for name in [
        local.spokenName, "it", "current tab", "claude", "the claude agent", "claude in \(local.where_)", local.id,
    ] {
        #expect(rig.box.others.resolve(name, against: rig.box.agents) == .none, "\(name)")
    }
}

@MainActor
@Test func aNameIsNotGuessedBeforeTheMachinesHaveAnswered() {
    let local = BrainAgent(
        kind: .claude, name: "", title: "Local work",
        location: .herdr(session: "default", paneID: "p", tabID: "t", workspaceID: "w"), status: .idle)
    guard case .elsewhere = OtherAgents(isLoaded: false).resolve("Claude Fix the header", against: [local]) else {
        Issue.record("the name may belong to a machine that is still loading")
        return
    }
    #expect(OtherAgents(isLoaded: false).resolve("Claude Local work", against: [local]) == .none)
    #expect(OtherAgents().resolve("Claude Fix the header", against: [local]) == .none, "a host without machines")
}

@MainActor
@Test func aBareKindMeansTheLocalAgentAndNewSessionsAreNotNames() async throws {
    let remote = snapshot([("claude", "", "idle"), ("claude", "Compare codex and claude", "idle")])
    let rig = try await OtherRig(["m1": remote, "m2": nil])
    for name in ["Claude", "codex", "the claude one"] {
        #expect(rig.box.others.resolve(name, against: rig.box.agents) == .none, "\(name)")
    }
    #expect(rig.box.others.resolve("Claude", against: []) != .none, "without a local one it is the remote one")
    let result = await rig.call("new_session", #"{"agent":"claude","kind":"tab"}"#)
    #expect(!result.contains("Nothing was done") && !result.contains("Which one"), "\(result)")

    let twins = snapshot([("claude", "Fix the header", "idle"), ("claude", "Fix the header", "done")])
    rig.machines.set("m1", twins)
    _ = await rig.call("list_agents", "{}")
    guard case .ambiguous(let names) = rig.box.others.resolve("fix the header", against: rig.box.agents) else {
        Issue.record("two agents with one name need a question")
        return
    }
    #expect(Set(names).count == 2)
}

@MainActor
@Test func aNamedMachineRulesOutThisHostHoweverWellAnAgentHereFits() async throws {
    let rig = try await OtherRig(["m1": laptop, "m2": nil])
    let names = ["Claude in api on laptop", "api on laptop", "Codex in reviewer on laptop"]
    for isSilent in [false, true] {
        if isSilent {
            rig.machines.set("m1", nil)
            _ = await rig.call("list_agents", "{}")
        }
        rig.commands = []
        rig.box.spokenTurns = ["run the tests"]
        for name in names {
            #expect(rig.box.others.resolve(name, against: rig.box.agents) != .none, "\(name)")
            let result = await rig.call("send_prompt", AgentToolbox.json(["agent": name, "text": "run the tests"]))
            #expect(result.contains("Nothing was done") || result.contains("Which one?"), "\(name): \(result)")
            #expect(!result.contains("on this host"), "\(name): \(result)")
        }
        #expect(rig.commands.isEmpty && rig.box.gate.pending == nil)
    }
    var tmux = try #require(rig.box.agents.first)
    tmux.location = .tmux(session: "laptop", windowIndex: 1, windowID: "@1", paneID: "%1")
    #expect(rig.box.others.resolve("claude on laptop", against: [tmux]) != .none, "a tmux session with that label")
    var backup = try #require(rig.box.agents.first)
    backup.title = "Fix the laptop backup"
    for name in ["Fix the laptop backup", "the laptop backup", "laptop backup"] {
        #expect(rig.box.others.resolve(name, against: [backup]) == .none, "its own title holds the label: \(name)")
    }
}

@MainActor
@Test func aHostWhoseHerdrHasNoMachinesHasACompleteList() async throws {
    let list = try fixture("list-agents.txt")
    let box = AgentToolbox(
        io: .init(
            exec: { $0.contains("list-panes") ? list : "" }, focus: { _ in true }, machines: { _ in "failed\n" }))
    #expect(!box.others.isLoaded)
    #expect(
        await eventually(.seconds(60)) {
            Task { await box.listAgents() }
            return box.others.isLoaded
        })
}

@MainActor
@Test func anExactNameThereBeatsAnyPartialMatchHere() {
    var others = OtherAgents(machines: ["laptop"])
    let remote = OtherAgent(
        kind: "Claude", label: "Fix the header", machine: "laptop",
        server: .machine(.init(id: "m1", label: "laptop", target: "laptop.test")), paneID: "p1", status: .idle)
    let local = BrainAgent(
        kind: .claude, name: "header", title: "header",
        location: .herdr(session: "default", paneID: "p", tabID: "t", workspaceID: "w"), status: .idle,
        cwd: "/src/header")
    others.agents = [remote]
    #expect(others.resolve("Claude Fix the header", against: [local]) == .found(remote))
    others.agents = []
    others.former = [remote]
    #expect(others.resolve("Claude Fix the header", against: [local]) != .none, "closed there, not opened here")
    #expect(others.resolve("header", against: [local]) == .none)
}

/// All machines answer, so only the name decides, not the refusal for an incomplete list.
@MainActor
@Test func onlyANameOfItsOwnKeepsAnAgentHereWhenTheNameHoldsAMachine() {
    func agent(_ kind: AgentKind, _ name: String, _ title: String?, _ folder: String) -> BrainAgent {
        BrainAgent(
            kind: kind, name: name, title: title,
            location: .herdr(session: "default", paneID: name + folder, tabID: "t", workspaceID: "w"), status: .idle,
            cwd: "/src/\(folder)")
    }
    var window = agent(.codex, "api", nil, "tools")
    window.location = .tmux(session: "work", windowIndex: 2, windowID: "@2", paneID: "%2")
    let here = [
        agent(.claude, "", "Fix the laptop backup", "api"), agent(.claude, "api", nil, "api"),
        agent(.codex, "api", "api", "api"), agent(.claude, "api", "api", "api"),
        agent(.codex, "Fix the login", "Fix the login", "tools"), window,
        agent(.codex, "", "Laptop", "laptop-setup"), agent(.claude, "", "Fix the header", "laptop"),
    ]
    let titles = [nil, "Fix the login", "Fix the laptop backup", "api"]
    let names = [
        "Claude on laptop", "Codex on laptop", "the laptop one", "Claude in api on laptop", "api on laptop",
        "Claude Fix the login on laptop", "Codex setup api laptop", "Claude fix the database on laptop",
        "Codex in api on laptop", "Codex Fix the login on laptop", "Codex in api tab 2 on laptop",
    ]
    for local in here.map({ [$0] }) + [here] {
        for title in titles {
            var others = OtherAgents(machines: ["laptop"])
            if let title {
                others.agents = [
                    OtherAgent(
                        kind: "Claude", label: title == "api" ? "" : title, machine: "laptop",
                        server: .machine(.init(id: "m1", label: "laptop", target: "laptop.test")), paneID: "p1",
                        status: .idle)
                ]
            }
            for name in names {
                #expect(
                    others.resolve(name, against: local) != .none,
                    "\(name), here \(local.map { $0.spokenName }), there \(title ?? "nothing")")
            }
            if title != "Fix the laptop backup" {
                for name in ["Fix the laptop backup", "the laptop backup", "Claude laptop backup"] {
                    #expect(others.resolve(name, against: [here[0]]) == .none, "\(name)")
                }
            }
        }
    }
}

@MainActor
@Test func aMachineThatHangsDoesNotDelayThePoll() async throws {
    let list = try fixture("list-agents.txt")
    let box = AgentToolbox(
        io: .init(
            exec: { $0.contains("list-panes") ? list : "" }, focus: { _ in true },
            machines: { _ in
                try? await Task.sleep(for: .seconds(30))
                return nil
            }))
    let start = ContinuousClock.now
    for _ in 0..<5 { await box.listAgents() }
    #expect(ContinuousClock.now - start < .seconds(5))
    #expect(box.snapshot?.hasPrefix(AgentToolbox.snapshotPrefix) == true)
}

@MainActor
@Test func theLiveVoiceKnowsHowManyAgentsAreOpenAlsoWhenTheListIsCut() {
    var local = (0..<8).map { index in
        BrainAgent(
            kind: .claude, name: "", title: "Local task number \(index)",
            location: .herdr(session: "default", paneID: "p\(index)", tabID: "t", workspaceID: "w"), status: .idle)
    }
    local[0].isCurrent = true
    var others = OtherAgents()
    others.agents = (0..<40).map {
        OtherAgent(
            kind: "Codex", label: "Remote task number \($0)", machine: "laptop",
            server: .machine(.init(id: "m1", label: "laptop", target: "laptop.test")), paneID: "q\($0)", status: .done)
    }
    others.unreachable = ["studio"]
    let facts = VoiceBrain.liveFacts(local, others: others)
    #expect(facts.contains("focused on host"))
    #expect(!facts.contains("on screen"))
    #expect(facts.hasPrefix("Agents now: 48 open (8 the app can control, 40 on laptop it can only read)."))
    #expect(facts.contains("Codex Remote task number 3 (done, not looked at yet, on laptop)."))
    #expect(facts.contains("more that only the app can name."))
    #expect(facts.hasSuffix("studio does not answer, its agents are unknown."))
    #expect(facts.utf8.count <= 1500)
    #expect(VoiceBrain.liveFacts([]) == "Agents now: none.")
}

#if os(macOS)
    @Test(arguments: [("127", ""), ("2", "failed\n")])
    @MainActor
    func theMachineListTellsAMissingHerdrFromAFailure(code: String, answer: String) throws {
        let command = try #require(
            MachineAgents.machinesCommand.range(of: "PATH=.*--json", options: .regularExpression))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", MachineAgents.machinesCommand.replacingCharacters(in: command, with: "sh -c 'exit \(code)'"),
        ]
        process.environment = ["PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        #expect(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == answer)
    }

    @MainActor
    @Test func uiTestsNeverSeeTheMachinesOfTheDeveloper() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", MachineAgents.machinesCommand]
        process.environment = ["PSH_HERDR_ONLY": "psh-uitest", "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        #expect(pipe.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }
#endif
