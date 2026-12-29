import Foundation
import Testing

@testable import BrainKit

/// One Herdr workspace. Tab 1 is on screen: a working Claude beside an idle Claude without a title. Tab 2 has an agent
/// beside a plain shell, tab 3 a waiting Claude.
@MainActor
private final class Rig {
    var commands: [String] = []
    var screens: [String: String] = [:]
    var panes: [[String: Any]] = [
        pane("p1", tab: "t1", "claude", "working", title: "Import the ledger", focused: true),
        pane("p2", tab: "t1", "claude", "idle"),
        pane("p3", tab: "t2", "codex", "idle", title: "Tidy the docs"),
        pane("p4", tab: "t2", nil, "unknown"),
        pane("p5", tab: "t3", "claude", "blocked", title: "Rename the header"),
    ]
    private(set) var box: AgentToolbox!

    init(_ turn: String, drop: Set<String> = []) async {
        panes.removeAll { drop.contains($0["pane_id"] as? String ?? "") }
        box = AgentToolbox(
            io: .init(
                exec: { [unowned self] in self.exec($0) }, focus: { _ in true },
                current: { CurrentTarget(herdrSession: "default") }, sleep: { _ in }))
        box.sessions = SessionToolbox(
            io: .init(
                exec: { [unowned self] in self.exec($0) },
                tabs: {
                    [
                        AppTab(
                            id: "a1", label: "herdr", backend: .herdr(session: "default", workspaceID: "w1"),
                            isCurrent: true)
                    ]
                }))
        await box.listAgents()
        commands = []
        box.spokenTurns = [turn]
    }

    private static func pane(
        _ id: String, tab: String, _ agent: String?, _ status: String, title: String? = nil, focused: Bool = false
    ) -> [String: Any] {
        var pane: [String: Any] = [
            "pane_id": id, "workspace_id": "w1", "tab_id": tab, "agent_status": status, "focused": focused,
            "cwd": "/home/dev/shop",
        ]
        if let agent { pane["agent"] = agent }
        if let title { pane["terminal_title_stripped"] = title }
        return pane
    }

    private func exec(_ command: String) -> String? {
        if command.contains("list-panes -a") {
            let tabs = Set(panes.compactMap { $0["tab_id"] as? String }).sorted()
            let snapshot: [String: Any] = [
                "version": "0.9.0", "protocol": 3, "focused_workspace_id": "w1", "focused_tab_id": "t1",
                "focused_pane_id": "p1", "panes": panes, "agents": panes.filter { $0["agent"] != nil },
                "workspaces": [
                    ["workspace_id": "w1", "number": 1, "label": "shop", "agent_status": "working", "focused": true]
                ],
                "tabs": tabs.map {
                    [
                        "tab_id": $0, "workspace_id": "w1", "label": String($0.dropFirst()),
                        "number": Int($0.dropFirst())!,
                    ]
                },
            ]
            return "@@psh-herdr:default@@\n" + AgentToolbox.json(["id": "s", "result": ["snapshot": snapshot]])
        }
        commands.append(command)
        if command.contains("pane read") { return screens.first { command.contains("'\($0.key)'") }?.value ?? "" }
        return "\n@@psh-exit:0@@"
    }

    var pressed: [String] { commands.filter { !$0.contains("pane read") } }

    func call(_ name: String, _ arguments: [String: Any]) async -> [String: Any] {
        let result = await box.call(ToolCall(id: "c", name: name, arguments: AgentToolbox.json(arguments)))
        return (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any] ?? [:]
    }

    func ids(_ result: [String: Any]) -> [String] {
        (result["candidates"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }
}

@MainActor
@Test func yesCloseItAfterAnOfferNeverClosesTheWorkingAgentOnScreen() async throws {
    let rig = await Rig("okay, yes close it.")
    for target in ["claude", "it", "", "claude pane", "current", "the claude session"] {
        let result = await rig.call("close", ["target": target])
        #expect((result["error"] as? String)?.hasPrefix("Which one?") == true, "\(target)")
        #expect(rig.ids(result).contains("herdr-pane:default:p2"), "\(target)")
        #expect(rig.box.gate.pending == nil, "\(target)")
    }
    let agent = await rig.call("close_agent", ["agent": "claude"])
    #expect(rig.ids(agent) == ["herdr:default:p1", "herdr:default:p2", "herdr:default:p5"])
    #expect(rig.box.gate.pending == nil)
    #expect(await rig.call("close_agent", [:])["candidates"] != nil)

    let offered = await rig.call("close", ["target": "herdr-pane:default:p2"])
    #expect(offered["status"] as? String == "needs_confirmation")
    #expect(
        offered["question"] as? String == "Should I close the claude Herdr pane in shop tab 1 and stop its programs?")
    guard case .confirmed(let held) = rig.box.gate.resolve(userTurn: "yes") else {
        return #expect(Bool(false), "a yes confirms it")
    }
    _ = await rig.box.perform(held)
    #expect(rig.pressed.count == 1 && rig.pressed[0].contains("pane close 'p2'"))
}

@MainActor
@Test func theWorkingAgentIsAskedAboutAsWorkingEvenWithItsExactName() async throws {
    let rig = await Rig("okay, yes close it.")
    let pane = await rig.call("close", ["target": "Import the ledger"])
    #expect(pane["status"] as? String == "needs_confirmation", "\"it\" does not name the agent on screen")
    #expect((pane["question"] as? String)?.contains("An agent is working in the") == true)
    let agent = await rig.call("close_agent", ["agent": "Claude Import the ledger"])
    #expect(agent["question"] as? String == "Claude Import the ledger is working right now. Should I close it anyway?")
    let workspace = await rig.call("close", ["target": "shop workspace"])
    #expect((workspace["question"] as? String)?.contains("An agent is working in the") == true)
}

@MainActor
@Test(arguments: ["close this one", "Close this.", "please close the current pane", "This one, close it."])
func theUsersOwnWordsCanMeanTheOneOnScreen(_ turn: String) async throws {
    let rig = await Rig(turn)
    let agent = await rig.call("close_agent", [:])
    #expect(agent["announcement"] as? String == "Closing Claude Import the ledger.")
    rig.box.gate.cancel()
    let pane = await rig.call("close", ["target": "this pane"])
    #expect((pane["announcement"] as? String)?.contains("Import the ledger") == true)
}

@Test(arguments: [
    "fix this and close it", "close it", "close that one", "I am done with this, close the docs", "",
    "keep this one and close the other", "leave this one, close it",
])
func otherWordsDoNotMeanTheOneOnScreen(_ turn: String) {
    #expect(!UserOrder.meansCurrent(turn))
}

@MainActor
@Test func thisOneIsNotTheOnlyAgentWhenItIsNotOnScreen() async throws {
    let rig = await Rig("close this one", drop: ["p1", "p2", "p3"])
    #expect(rig.box.agents.map(\.isCurrent) == [false])
    #expect(await rig.call("close_agent", [:])["status"] as? String == "needs_confirmation")
}

@MainActor
@Test func thisOneNeverClosesMoreThanThePaneWithoutAQuestion() async throws {
    let rig = await Rig("close this one")
    for wider in ["herdr-workspace:default:w1", "herdr-tab:default:t1"] {
        #expect(await rig.call("close", ["target": wider])["status"] as? String == "needs_confirmation", "\(wider)")
        rig.box.gate.cancel()
    }
    rig.box.spokenTurns = ["close this workspace"]
    #expect(await rig.call("close", ["target": "this workspace"])["announcement"] != nil)
}

@MainActor
@Test func aPartOfANameCountsOnlyWhenItFitsOne() async throws {
    let rig = await Rig("close the header one")
    #expect(await rig.call("close_agent", ["agent": "header"])["question"] != nil)
    rig.box.gate.cancel()
    #expect(rig.ids(await rig.call("close_agent", ["agent": "shop"])).count == 4)
    #expect(rig.ids(await rig.call("close", ["target": "old header"])) == ["herdr-tab:default:t3"])
    #expect(rig.ids(await rig.call("close", ["target": "the"])).count > 1)
    #expect((await rig.call("close", ["target": "billing"])["error"] as? String)?.contains("Nothing matches") == true)
    #expect(rig.box.gate.pending == nil && rig.pressed.isEmpty)
}

@MainActor
@Test func aSplitTabIsNotItsPaneAndTheShellBesideAnAgentHasAName() async throws {
    let rig = await Rig("close the empty pane")
    #expect(rig.box.snapshot?.contains(#"Herdr pane "shop" in shop tab 2 (no agent)"#) == true)
    for name in ["empty pane", "shop Herdr pane in shop tab 2", "the pane without an agent"] {
        let held = await rig.call("close", ["target": name])
        #expect((held["question"] ?? held["announcement"]) as? String != nil, "\(name): \(held)")
        #expect(rig.box.gate.pending?.action == .session(.close(target: "herdr-pane:default:p4")), "\(name)")
        rig.box.gate.cancel()
    }
    _ = await rig.call("close", ["target": "Tidy the docs"])
    #expect(rig.box.gate.pending?.action == .session(.close(target: "herdr-pane:default:p3")))
    _ = await rig.call("close", ["target": "tab 2"])
    #expect(rig.box.gate.pending?.action == .session(.close(target: "herdr-tab:default:t2")))
}

@MainActor
@Test func anInterruptAsksWhichOnlyWhenSeveralAgentsWork() async throws {
    let rig = await Rig("interrupt it")
    for arguments in [["key": "esc"], ["key": "esc", "agent": "claude"], ["key": "ctrl_c", "target": "it"]] {
        #expect((await rig.call("send_key", arguments)["announcement"] as? String)?.contains("Interrupting") == true)
        rig.box.gate.cancel()
    }
    rig.box.spokenTurns = ["interrupt codex"]
    let other = await rig.call("send_key", ["key": "esc", "agent": "Claude Import the ledger"])
    #expect(other["status"] as? String == "needs_confirmation", "the user named another agent")
    rig.box.gate.cancel()
    rig.box.spokenTurns = ["interrupt it"]
    rig.panes[2]["agent_status"] = "working"
    await rig.box.listAgents()
    rig.commands = []
    for arguments in [["key": "esc"], ["key": "ctrl_c", "target": "it"], ["key": "ctrl_d", "target": "claude"]] {
        #expect(rig.ids(await rig.call("send_key", arguments)).count > 1, "\(arguments)")
    }
    #expect(rig.box.gate.pending == nil && rig.pressed.isEmpty)
    #expect(await rig.call("send_key", ["key": "up", "target": "it"])["done"] != nil, "an arrow key needs no name")
}

@MainActor
@Test func anApprovalAsksWhichWhenTwoAgentsWait() async throws {
    let permission = try fixture("claude-permission.screen.txt")
    let rig = await Rig("yes")
    rig.panes[0]["agent_status"] = "blocked"
    rig.screens = ["p1": permission, "p5": permission]
    await rig.box.listAgents()
    rig.commands = []
    for (tool, arguments) in [
        ("answer_question", ["option": "1"]), ("answer_question", ["agent": "claude", "option": "1"]),
        ("send_key", ["key": "enter"]),
    ] {
        let result = await rig.call(tool, arguments)
        #expect(rig.ids(result) == ["herdr:default:p1", "herdr:default:p5"], "\(tool) \(arguments): \(result)")
    }
    #expect(rig.box.gate.pending == nil && rig.pressed.isEmpty)
    let named = await rig.call("answer_question", ["agent": "Claude Rename the header", "option": "1"])
    #expect((named["question"] as? String)?.contains("Claude Rename the header") == true)
}

@MainActor
@Test func turningOffPermissionPromptsNeedsAnExactAgent() async throws {
    let rig = await Rig("skip the permissions there")
    #expect(rig.ids(await rig.call("skip_permissions", ["agent": "claude"])).count == 3)
    #expect(rig.ids(await rig.call("skip_permissions", [:])).count == 4)
    #expect(rig.box.gate.pending == nil)
    _ = await rig.call("skip_permissions", ["agent": "Codex Tidy the docs"])
    #expect(rig.box.gate.pending?.action == .session(.skipPermissions(target: "herdr-pane:default:p3")))
}

@MainActor
@Test func easyActionsStillTakeTheAgentOnScreenWithoutAName() async throws {
    let rig = await Rig("tell it to run the tests")
    #expect(await rig.call("send_prompt", ["text": "Run the tests"])["done"] as? String == "Sent.")
    #expect(rig.pressed.last?.contains("p1") == true)
    #expect(await rig.call("focus_agent", ["agent": "claude"])["done"] != nil)
    #expect(await rig.call("read_screen", ["target": "claude"])["screen"] != nil)
}
