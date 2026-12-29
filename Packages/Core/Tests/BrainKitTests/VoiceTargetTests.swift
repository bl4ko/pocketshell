import Foundation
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
                }))
        return box
    }()
}

@MainActor
@Test func twoMatchingPanesDoNotDefaultToTheBusyCurrentOne() async throws {
    let host = SplitHost()
    let box = host.box
    await box.listAgents()
    box.spokenTurns = ["I see an empty pane on the right", "Okay, yes close it."]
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
