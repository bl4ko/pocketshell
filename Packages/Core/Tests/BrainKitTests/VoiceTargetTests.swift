import Foundation
import HerdrKit
import Models
import Testing

@testable import BrainKit

private let split = """
    @@psh-herdr:default@@
    {"result":{"snapshot":{
        "version":"0.9.5","protocol":3,
        "focused_workspace_id":"w1","focused_tab_id":"w1:t8","focused_pane_id":"w1:p1",
        "workspaces":[{"workspace_id":"w1","number":1,"label":"work","agent_status":"working","focused":true}],
        "tabs":[{"workspace_id":"w1","tab_id":"w1:t8","label":"16","number":110}],
        "layouts":[{"tab_id":"w1:t8","focused_pane_id":"w1:p1","zoomed":false,"panes":[
            {"pane_id":"w1:p2","rect":{"x":41,"y":0,"width":39,"height":40}},
            {"pane_id":"w1:p1","rect":{"x":0,"y":0,"width":40,"height":40}}]}],
        "agents":[
            {"agent":"claude","agent_status":"working","focused":true,"pane_id":"w1:p1","tab_id":"w1:t8",
             "workspace_id":"w1","terminal_title_stripped":"App review"},
            {"agent":"claude","agent_status":"idle","focused":false,"pane_id":"w1:p2","tab_id":"w1:t8",
             "workspace_id":"w1"}],
        "panes":[
            {"agent":"claude","agent_status":"working","focused":true,"pane_id":"w1:p1","tab_id":"w1:t8",
             "workspace_id":"w1","cwd":"/work/app"},
            {"agent":"claude","agent_status":"idle","focused":false,"pane_id":"w1:p2","tab_id":"w1:t8",
             "workspace_id":"w1","cwd":"/work/app"}]
    }}}
    """

@MainActor
private final class SplitHost {
    var listing = split
    var commands: [String] = []

    func snapshot() throws -> HerdrSnapshot {
        let rows = split.split(separator: "\n", maxSplits: 1)
        return try #require(Herdr.parseSnapshot(String(rows[1])))
    }

    func load(_ snapshot: HerdrSnapshot) throws {
        let data = try JSONEncoder().encode(["result": ["snapshot": snapshot]])
        listing = split.prefix(while: { $0 != "\n" }) + "\n" + String(decoding: data, as: UTF8.self)
    }

    func useShells(zoomed: Bool = false, firstLabel: String? = nil) throws {
        var snapshot = try snapshot()
        snapshot.agents = []
        snapshot.layouts?[0].zoomed = zoomed
        snapshot.panes?[0].label = firstLabel
        let panes = try #require(snapshot.panes)
        for index in panes.indices {
            snapshot.panes?[index].agent = nil
            snapshot.panes?[index].status = .unknown
        }
        var other = try #require(snapshot.panes?.last)
        other.paneID = "w1:p3"
        other.tabID = "w1:t2"
        other.label = "logs"
        snapshot.tabs?.append(HerdrTab(tabID: other.tabID, workspaceID: "w1", label: "2", number: 2))
        snapshot.panes?.append(other)
        for (number, label, count) in [(2, "infra", 2), (3, "stage", 1)] {
            var workspace = snapshot.workspaces[0]
            workspace.workspaceID = "w\(number)"
            workspace.number = number
            workspace.label = label
            workspace.focused = false
            snapshot.workspaces.append(workspace)
            for index in 1...count {
                var pane = other
                pane.workspaceID = workspace.workspaceID
                pane.tabID = "w\(number):t\(index)"
                pane.paneID = "w\(number):p\(index)"
                pane.label = "\(label) worker \(index)"
                snapshot.tabs?.append(HerdrTab(tabID: pane.tabID, workspaceID: pane.workspaceID, label: "job \(index)"))
                snapshot.panes?.append(pane)
            }
        }
        try load(snapshot)
    }

    lazy var box: AgentToolbox = {
        let exec: @MainActor (String) async -> String? = { [unowned self] command in
            if command.contains("list-panes") { return listing }
            commands.append(command)
            return ""
        }
        let box = AgentToolbox(
            io: .init(exec: exec, focus: { _ in true }, current: { CurrentTarget(herdrSession: "default") }))
        box.sessions = SessionToolbox(
            io: .init(
                exec: exec,
                tabs: {
                    [
                        AppTab(
                            id: "t", label: "herdr", backend: .herdr(session: "default", workspaceID: "w1"),
                            isCurrent: true)
                    ]
                },
                snippets: { [Snippet(name: "deploy", command: "make deploy"), Snippet(name: "usage", command: "df")] }))
        return box
    }()
}

@MainActor
@Test(arguments: ["Okay, yes close it.", "Go ahead and close it."])
func twoMatchingPanesDoNotDefaultToTheBusyCurrentOne(_ followUp: String) async throws {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = ["I see an empty pane on the right", followUp]
    for (tool, args) in [
        ("close", #"{"target":"claude"}"#),
        ("close_agent", #"{"agent":"claude"}"#),
        ("close", #"{"target":"herdr-pane:default:w1:p1"}"#),
    ] {
        let result = await box.call(ToolCall(id: "c", name: tool, arguments: args))
        #expect(AgentToolbox.failure(result)?.contains("Which") == true, "\(result)")
        #expect(box.gate.pending == nil)
    }
    #expect(host.commands.isEmpty)
    let note = try #require(box.snapshot)
    #expect(note.contains("left") && note.contains("right"))
    let offered = ToolCall(id: "c", name: "close", arguments: #"{"target":"herdr-pane:default:w1:p2"}"#)
    _ = await box.call(offered)
    let named = try #require(box.gate.pending)
    #expect(!named.announced && named.question.contains("right"))
    #expect(named.action == .session(.close(target: "herdr-pane:default:w1:p2")))
    box.gate.cancel()
    box.spokenTurns = ["All right, close it."]
    let right = ToolCall(id: "c", name: "close", arguments: #"{"target":"right pane"}"#)
    #expect(AgentToolbox.failure(await box.call(right)) != nil)
    #expect(box.gate.pending == nil)
    box.spokenTurns = ["Close Claude."]
    let guessed = ToolCall(id: "c", name: "close_agent", arguments: #"{"agent":"Claude in 16"}"#)
    #expect(AgentToolbox.failure(await box.call(guessed)) != nil)
    #expect(box.gate.pending == nil)
    box.spokenTurns = ["Close the right pane."]
    let wrong = ToolCall(id: "c", name: "close", arguments: #"{"target":"left pane"}"#)
    #expect(AgentToolbox.failure(await box.call(wrong)) != nil)
    #expect(box.gate.pending == nil)
    _ = await box.call(right)
    let pending = try #require(box.gate.pending)
    #expect(pending.action == .session(.close(target: "herdr-pane:default:w1:p2")))
    #expect(pending.question.contains("right"))
    _ = await box.perform(pending)
    #expect(host.commands.count == 1 && host.commands[0].contains("pane close 'w1:p2'"))
}

@MainActor
@Test(arguments: [
    "Run ls in the shell.", "Run ls in the empty shell.", "Run ls in that shell.", "Run it in the shell.",
    "Run ls in the shell in tab 16.", "Run ls in the shell in work.", "Run ls in the shell in this tab.",
])
func theShellMeansOnlyTheSoleShell(_ turn: String) async throws {
    let host = SplitHost()
    var snapshot = try host.snapshot()
    snapshot.agents.removeLast()
    snapshot.panes?[1].agent = nil
    snapshot.panes?[1].status = .unknown
    try host.load(snapshot)
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [turn]
    func send(_ side: String) async -> String {
        let args = AgentToolbox.json(["target": "\(side) pane", "text": "ls", "enter": true])
        return await box.call(ToolCall(id: "c", name: "send_text", arguments: args))
    }
    #expect(AgentToolbox.failure(await send("left")) != nil && box.gate.pending == nil)
    let result = await send("right")
    #expect(
        box.gate.pending?.action == .session(.send(target: "herdr-pane:default:w1:p2", text: "ls", enter: true)),
        "\(result)")
    box.gate.cancel()
    snapshot.agents.removeAll()
    snapshot.panes?[0].agent = nil
    snapshot.panes?[0].status = .unknown
    try host.load(snapshot)
    await box.listAgents()
    #expect(AgentToolbox.failure(await send("right")) != nil && box.gate.pending == nil)
    #expect(host.commands.isEmpty)
}

@MainActor
@Test(arguments: ["the shell in the api tab", "the api shell", "the shell in tab 2"])
func aShellRequestCannotTypeIntoATabRunningAnAgent(_ address: String) async throws {
    let host = SplitHost()
    var snapshot = try host.snapshot()
    var agent = try #require(snapshot.agents.last)
    var pane = try #require(snapshot.panes?.last)
    agent.paneID = "w1:p3"
    agent.tabID = "w1:t2"
    pane.paneID = agent.paneID
    pane.tabID = agent.tabID
    snapshot.tabs?.append(HerdrTab(tabID: pane.tabID, workspaceID: "w1", label: "api", number: 2))
    snapshot.panes?.append(pane)
    snapshot.agents.append(agent)
    let box = host.box
    let call = ToolCall(
        id: "c", name: "run_snippet", arguments: #"{"name":"usage","target":"herdr-pane:default:w1:p3"}"#)
    box.spokenTurns = ["Run usage in \(address)."]
    for (tabID, paneID) in [("w1:t8", "w1:p1"), (pane.tabID, pane.paneID)] {
        snapshot.focusedTabID = tabID
        snapshot.focusedPaneID = paneID
        try host.load(snapshot)
        await box.listAgents()
        #expect(AgentToolbox.failure(await box.call(call)) != nil)
        #expect(host.commands.isEmpty && box.gate.pending == nil)
    }
    box.spokenTurns = ["Run usage in the pane in the api tab."]
    #expect(AgentToolbox.failure(await box.call(call)) == nil)
    #expect(host.commands.last?.contains("pane send-text 'w1:p3'") == true)
}

@MainActor
@Test(arguments: [
    "Run ls in the shell.", "Run ls in that shell.", "Run ls in my shell.", "Open a new shell and run ls.",
    "A plain shell.", "The shell is ready, run ls.", "Run ls in the shell tab.",
])
func aSingleVisibleShellStaysReachableWithAnotherShellInTheBackground(_ turn: String) async throws {
    let host = SplitHost()
    var snapshot = try host.snapshot()
    snapshot.agents.removeLast()
    snapshot.panes?[1].agent = nil
    snapshot.panes?[1].status = .unknown
    var shell = try #require(snapshot.panes?.last)
    shell.paneID = "w1:p3"
    shell.tabID = "w1:t2"
    snapshot.tabs?.append(HerdrTab(tabID: shell.tabID, workspaceID: "w1", label: "new", number: 2))
    snapshot.panes?.append(shell)
    snapshot.focusedTabID = shell.tabID
    snapshot.focusedPaneID = shell.paneID
    try host.load(snapshot)
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [turn]
    for pane in ["w1:p1", "w1:p2"] {
        let args = AgentToolbox.json(["target": "herdr-pane:default:" + pane, "text": "ls", "enter": true])
        let wrong = ToolCall(id: "w", name: "send_text", arguments: args)
        #expect(AgentToolbox.failure(await box.call(wrong)) != nil)
        #expect(box.gate.pending == nil && host.commands.isEmpty)
    }
    let current = ToolCall(id: "c", name: "send_text", arguments: #"{"text":"ls","enter":true}"#)
    let result = await box.call(current)
    #expect(AgentToolbox.failure(result) == nil, "\(result)")
    let pending = try #require(box.gate.pending)
    #expect(host.commands.isEmpty)
    _ = await box.perform(pending)
    #expect(host.commands.last?.contains("pane send-text 'w1:p3'") == true)
}

@MainActor
@Test(arguments: [
    "in the other pane", "in another shell", "here, not in the right pane", "anywhere except the left pane",
    "in the right pane or the left one", "but don't touch the right shell", "here, never in the left pane",
    "in the pane next to the left one", "here instead of the right pane", "in the opposite terminal",
    "in the pane that isn't on the right", "in the second pane", "in the right shell if the tests pass",
    "here rather than in the left pane", "while avoiding the left pane", "in a different pane",
    "on the opposite side", "in the second one", "in the next one",
])
func anExcludedOrUnclearPaneCannotReceiveTextOrASnippet(_ address: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    for (tool, text) in [("send_text", "ls"), ("run_snippet", "usage")] {
        box.spokenTurns = ["Run \(text) \(address)."]
        for target in ["left pane", "right pane", nil] {
            var args: [String: Any] = tool == "send_text" ? ["text": text, "enter": true] : ["name": text]
            args["target"] = target
            let result = await box.call(ToolCall(id: "c", name: tool, arguments: AgentToolbox.json(args)))
            #expect(AgentToolbox.failure(result) != nil, "\(result)")
            #expect(box.gate.pending == nil && host.commands.isEmpty)
        }
    }
}

@MainActor
@Test(arguments: [
    ("pane 2", "tab 2"), ("pane 1", "left pane"), ("pane 110", "left pane"),
    ("shell 2", "tab 2"), ("terminal 2", "tab 2"), ("split 2", "tab 2"),
    ("pane 1 in work", "left pane"), ("pane 110 in work", "left pane"), ("pane 1 in tab 16", "left pane"),
    ("my pane 1", "left pane"), ("the pane in tab 16", "left pane"),
    ("the pane in the infra workspace", "infra"), ("the pane in workspace 2", "infra"),
    ("pane 2 in the infra workspace", "herdr-pane:default:w2:p1"),
])
func aPaneNumberCannotAddressATabOrWorkspace(_ address: String, _ target: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    let call = ToolCall(
        id: "c", name: "run_snippet", arguments: AgentToolbox.json(["name": "usage", "target": target]))
    box.spokenTurns = ["Run usage in \(address)."]
    #expect(AgentToolbox.failure(await box.call(call)) != nil)
    #expect(host.commands.isEmpty && box.gate.pending == nil)
}

@MainActor
@Test(arguments: [
    ("the pane in workspace 3", "w3:p1"), ("the pane in the stage workspace", "w3:p1"),
    ("infra worker 2 Herdr pane in infra", "w2:p2"),
])
func aWorkspaceReferenceNeedsOnePaneOrAPaneName(_ address: String, _ id: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = ["Run usage in \(address)."]
    let wrong = ToolCall(id: "w", name: "run_snippet", arguments: #"{"name":"usage","target":"left pane"}"#)
    #expect(AgentToolbox.failure(await box.call(wrong)) != nil && host.commands.isEmpty)
    let args = AgentToolbox.json(["name": "usage", "target": "herdr-pane:default:" + id])
    let result = await box.call(ToolCall(id: "c", name: "run_snippet", arguments: args))
    #expect(AgentToolbox.failure(result) == nil, "\(result)")
    #expect(host.commands.last?.contains("pane send-text '\(id)'") == true)
}

@MainActor
@Test(arguments: ["tab 2", "the logs pane", "the pane in tab 2", "logs Herdr pane in work", "the logs shell"])
func anExplicitlyNamedPaneInAnotherTabRemainsReachable(_ address: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    let call = ToolCall(
        id: "c", name: "run_snippet", arguments: #"{"name":"usage","target":"herdr-pane:default:w1:p3"}"#)
    box.spokenTurns = ["Run usage in \(address)."]
    #expect(AgentToolbox.failure(await box.call(call)) == nil)
    #expect(host.commands.last?.contains("pane send-text 'w1:p3'") == true)
}

@MainActor
@Test(arguments: [
    "Please run the usage snippet in the right pane.", "In the right pane, run usage.",
    "In the right pane, run the usage snippet.", "In the right pane, run usage please.",
    "Go ahead and run usage in the right pane.",
    "Run usage on the right.", "Okay, run usage in the right one.", "Run usage in the right shell please.",
    "The right one, please.", "Let's run usage on the right.", "I’d like you to run usage in the right shell.",
    "Run it in the right pane.", "Run it on the right.", "Run that in my right pane.", "My right pane.",
    "Run usage in the right pane in tab 16.", "Run usage in this right pane.",
])
func aDirectPaneAddressCanComeBeforeOrAfterTheCommand(_ turn: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [turn]
    let wrong = ToolCall(id: "w", name: "run_snippet", arguments: #"{"name":"usage","target":"left pane"}"#)
    #expect(AgentToolbox.failure(await box.call(wrong)) != nil && host.commands.isEmpty)
    let call = ToolCall(id: "c", name: "run_snippet", arguments: #"{"name":"usage","target":"right pane"}"#)
    let result = await box.call(call)
    #expect(AgentToolbox.failure(result) == nil, "\(result)")
    #expect(host.commands.last?.contains("pane send-text 'w1:p2'") == true)
}

@MainActor
@Test(arguments: [
    "Run usage in the current pane.", "Run usage in this pane.", "Run usage in the current shell.",
    "Run usage in this shell.", "Run it in this pane.",
])
func aCommandCanNameTheCurrentPane(_ turn: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [turn]
    let wrong = await box.call(
        ToolCall(id: "w", name: "run_snippet", arguments: #"{"name":"usage","target":"right pane"}"#))
    #expect(AgentToolbox.failure(wrong) != nil && host.commands.isEmpty)
    let result = await box.call(ToolCall(id: "c", name: "run_snippet", arguments: #"{"name":"usage"}"#))
    #expect(AgentToolbox.failure(result) == nil, "\(result)")
    #expect(host.commands.last?.contains("pane send-text 'w1:p1'") == true)
}

@MainActor
@Test func anActiveAgentIsNotTheCurrentShell() async {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = ["Run usage in this shell."]
    let result = await box.call(ToolCall(id: "c", name: "run_snippet", arguments: #"{"name":"usage"}"#))
    #expect(AgentToolbox.failure(result) != nil)
    #expect(host.commands.isEmpty && box.gate.pending == nil)
}

@MainActor
@Test(arguments: ["echo left", "echo not left", "echo other"])
func typedWordsAreNotTheDestinationOfACommand(_ text: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = ["Run \(text) in the shell on the right now."]
    let args = AgentToolbox.json(["target": "right pane", "text": text, "enter": true])
    let result = await box.call(ToolCall(id: "c", name: "send_text", arguments: args))
    #expect(AgentToolbox.failure(result) == nil, "\(result)")
    #expect(box.gate.pending?.announced == !text.contains("not"))
    #expect(
        box.gate.pending?.action == .session(.send(target: "herdr-pane:default:w1:p2", text: text, enter: true)))
    box.gate.cancel()
    box.spokenTurns = ["All right, run top right now."]
    let current = ToolCall(id: "c", name: "send_text", arguments: #"{"text":"top","enter":true}"#)
    #expect(await box.call(current).contains("announced"))
    #expect(host.commands.isEmpty)
}

@MainActor
@Test(arguments: [nil, "right"])
func aSnippetOrCloseCannotGuessASideWhenTheSplitIsZoomed(_ label: String?) async throws {
    let host = SplitHost()
    try host.useShells(zoomed: true, firstLabel: label)
    let box = host.box
    await box.listAgents()
    box.spokenTurns = ["Run usage in the right pane."]
    let result = await box.call(ToolCall(id: "s", name: "run_snippet", arguments: #"{"name":"usage"}"#))
    #expect(AgentToolbox.failure(result) != nil)
    box.spokenTurns = ["Close the right pane."]
    let close = ToolCall(id: "c", name: "close", arguments: #"{"target":"herdr-pane:default:w1:p1"}"#)
    #expect(AgentToolbox.failure(await box.call(close)) != nil)
    #expect(box.gate.pending == nil && host.commands.isEmpty)
}

@MainActor
@Test(arguments: [
    "Close it right now.", "Close right now.", "Close it right away.", "The tests were right. Close it.",
    "Keep the right pane, close the other one.", "Leave the right pane open. Close the other one.",
    "The right pane is still working. Close the other one.", "Yes, that is the right one. Close it.",
    "Keep the right pane. Close it.", "Close the other one and keep the right pane.",
    "Close it. Leave the right pane open.", "The right pane is still working. Close it.",
    "Close the pane except the right Claude pane.", "Close the other right pane.",
    "Close it, not the right pane.", "Close the right Codex pane.", "Close the right App review pane.",
])
func mentioningTheRightPaneDoesNotOrderItClosed(_ turn: String) async {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [turn]
    for (name, arguments) in [
        ("close", #"{"target":"right pane"}"#),
        ("close_agent", #"{"agent":"herdr:default:w1:p2"}"#),
    ] {
        let result = await box.call(ToolCall(id: "c", name: name, arguments: arguments))
        #expect(AgentToolbox.failure(result)?.contains("Which") == true, "\(result)")
        #expect(box.gate.pending == nil && host.commands.isEmpty)
    }
}

@MainActor
@Test(arguments: [
    "Keep the right pane.", "Leave the right pane open.", "That's the right one.",
])
func anEarlierMentionOfASideDoesNotProposeClosingIt(_ previous: String) async {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [previous, "Yes, close it."]
    let close = ToolCall(id: "c", name: "close", arguments: #"{"target":"right pane"}"#)
    #expect(AgentToolbox.failure(await box.call(close))?.contains("Which") == true)
    #expect(box.gate.pending == nil && host.commands.isEmpty)
}

@MainActor
@Test(arguments: [
    "The tests on the right side pass. Close App review.",
    "Leave the right pane open and close the left pane.",
])
func theTargetOfCloseTakesPrecedenceOverAnEarlierSide(_ turn: String) async {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [turn]
    let close = ToolCall(id: "c", name: "close", arguments: #"{"target":"left pane"}"#)
    _ = await box.call(close)
    #expect(box.gate.pending?.action == .session(.close(target: "herdr-pane:default:w1:p1")))
    #expect(host.commands.isEmpty)
}

@MainActor
@Test(arguments: ["right terminal", "right shell", "right empty pane", "shell on the right"])
func typingAndSnippetsRespectTheSpokenSide(_ description: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    let left = "herdr-pane:default:w1:p1"
    let right = "herdr-pane:default:w1:p2"
    for (tool, command) in [("send_text", "ls"), ("run_snippet", "deploy"), ("run_snippet", "usage")] {
        box.spokenTurns = ["Run \(command) in the \(description)."]
        func run(_ target: String?) async -> String {
            var args: [String: Any] = tool == "send_text" ? ["text": command, "enter": true] : ["name": command]
            args["target"] = target
            return await box.call(ToolCall(id: "c", name: tool, arguments: AgentToolbox.json(args)))
        }
        for target in [left, nil] {
            let result = await run(target)
            #expect(AgentToolbox.failure(result) != nil, "\(result)")
            #expect(box.gate.pending == nil && host.commands.isEmpty)
            box.gate.cancel()
            host.commands.removeAll()
        }
        for target in [right, description] {
            let result = await run(target)
            if command == "usage" {
                #expect(AgentToolbox.failure(result) == nil, "\(result)")
                #expect(host.commands.last?.contains("pane send-text 'w1:p2'") == true)
            } else {
                let expected: SessionAction =
                    tool == "send_text"
                    ? .send(target: right, text: command, enter: true) : .snippet(name: command, target: right)
                #expect(box.gate.pending?.action == .session(expected), "\(result)")
                #expect(box.gate.pending?.announced == true && host.commands.isEmpty, "\(result)")
            }
            box.gate.cancel()
            host.commands.removeAll()
        }
    }
}

@MainActor
@Test(arguments: [
    "The right shell.", "Close the shell on the right.", "Close the empty pane on the right.",
    "Yes, the right one.", "Okay, the right terminal.", "Close the right pane, it's empty.",
])
func aShellCanBeIdentifiedByItsSide(_ turn: String) async throws {
    let host = SplitHost()
    try host.useShells()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [turn]
    let wrong = ToolCall(id: "w", name: "close", arguments: #"{"target":"left pane"}"#)
    #expect(AgentToolbox.failure(await box.call(wrong)) != nil)
    #expect(box.gate.pending == nil)
    let right = ToolCall(id: "r", name: "close", arguments: #"{"target":"right pane"}"#)
    let result = await box.call(right)
    #expect(box.gate.pending?.action == .session(.close(target: "herdr-pane:default:w1:p2")), "\(result)")
    #expect(host.commands.isEmpty)
}

@MainActor
@Test func allRightDoesNotAddressTheRightPane() async {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = ["All right, run ls."]
    #expect(box.notice(for: .send(target: "herdr-pane:default:w1:p2", text: "ls", enter: true)) == nil)
}

@MainActor
@Test(arguments: [
    "The right pane, close it.", "Close the one on the right.", "Close the right pane.",
    "The right pane, close it right now.", "Close the right pane please.",
    "Shut down the right pane.", "Shut the right pane down.", "Close the right pane for me.", "Close that right pane.",
    "Close the one on the right side.", "Close the pane on the right now.",
])
func theSideCanComeBeforeOrAfterTheOrder(_ turn: String) async {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = [turn]
    let close = ToolCall(id: "c", name: "close", arguments: #"{"target":"right pane"}"#)
    _ = await box.call(close)
    #expect(box.gate.pending?.action == .session(.close(target: "herdr-pane:default:w1:p2")))
    #expect(host.commands.isEmpty)
}

@MainActor
@Test func bothCloseToolsAcceptOnlyTheSideAndNameTheUserPicked() async throws {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    let pane = try #require(box.sessions?.sessions.first { $0.paneSide == "right" })
    for turn in [
        "Close the right Claude pane.", "The right Claude pane.", "The right Claude.", pane.spokenName,
        "Right Claude pane in work tab 16.", "Close the Claude pane on the right.",
    ] {
        box.spokenTurns = [turn]
        for (tool, key, prefix, action) in [
            ("close", "target", "herdr-pane:", AgentAction.session(.close(target: pane.id))),
            ("close_agent", "agent", "herdr:", .close(agentID: "herdr:default:w1:p2")),
        ] {
            func call(_ id: String) async -> String {
                await box.call(
                    ToolCall(id: "c", name: tool, arguments: AgentToolbox.json([key: prefix + "default:" + id])))
            }
            #expect(AgentToolbox.failure(await call("w1:p1"))?.contains("Which") == true, "\(turn)")
            #expect(box.gate.pending == nil)
            let result = await call("w1:p2")
            #expect(box.gate.pending?.action == action, "\(turn) \(tool) \(result)")
            box.gate.cancel()
        }
    }
    #expect(host.commands.isEmpty)
}

@MainActor
@Test func projectAloneDoesNotAddressTheNewAgentInsteadOfTheEarlierOne() async throws {
    let host = SplitHost()
    host.listing = split.replacingOccurrences(of: "/work/app", with: "/work/testproject")
        .replacingOccurrences(of: "App review", with: "TestProject review")
        .replacingOccurrences(
            of: #""agent":"claude","agent_status":"idle""#,
            with: #""agent":"codex","agent_status":"idle","terminal_title_stripped":"testproject""#)
    let box = host.box
    await box.listAgents()
    let call = ToolCall(
        id: "c", name: "send_prompt",
        arguments: #"{"agent":"Codex testproject","text":"Fix the screen.","gist":"Fix the screen."}"#)
    box.spokenTurns = ["Send to the test project session to fix the screen."]
    let result = await box.call(call)
    #expect(AgentToolbox.failure(result)?.contains("Which") == true, "\(result)")
    #expect(box.gate.pending == nil && host.commands.isEmpty)
    box.spokenTurns = ["Tell the test project session Codex is not visible."]
    for (tool, arguments) in [
        ("send_prompt", #"{"agent":"Codex testproject","text":"Codex is not visible."}"#),
        ("send_text", #"{"target":"herdr-pane:default:w1:p2","text":"Codex is not visible.","enter":true}"#),
    ] {
        let response = await box.call(ToolCall(id: "m", name: tool, arguments: arguments))
        #expect(AgentToolbox.failure(response)?.contains("Which") == true, "\(response)")
        #expect(box.gate.pending == nil && host.commands.isEmpty)
    }
    box.spokenTurns = ["Tell Claude or Codex in test project to fix the screen."]
    #expect(AgentToolbox.failure(await box.call(call))?.contains("Which") == true)
    #expect(box.gate.pending == nil && host.commands.isEmpty)
    box.spokenTurns = ["Tell Codex in test project to fix the screen."]
    #expect(await box.call(call).contains("Sent."))
    #expect(host.commands.last?.contains("agent prompt 'w1:p2'") == true)
}

@MainActor
@Test func anInstructionThatSharesAWordWithAnAgentTitleDoesNotIdentifyTheRecipient() async {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = ["Tell the app session to review this."]
    let call = ToolCall(
        id: "c", name: "send_prompt",
        arguments: #"{"agent":"Claude App review","text":"Review this."}"#)
    #expect(AgentToolbox.failure(await box.call(call))?.contains("Which") == true)
    #expect(box.gate.pending == nil && host.commands.isEmpty)
    box.spokenTurns = ["Tell the App Review session to review this."]
    #expect(await box.call(call).contains("Sent."))
    #expect(host.commands.count == 1)
}
