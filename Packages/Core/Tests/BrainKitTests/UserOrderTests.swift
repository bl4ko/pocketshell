import Foundation
import MonitorKit
import Testing

@testable import BrainKit

@Test(arguments: [
    "Okay, close it.", "can you close the api session", "Can you close api?", "could you please close api?",
    "No, close the codex one.", "Wait. Close api.", "I said close it!", "I want you to close api",
    "Is api done? Close it.",
    "go ahead and close the api session", "commit everything and close api", "Codex in api, close it.",
    "you can close api",
    "Actually, close api.", "Uh, now just close it please.",
])
func anOrderToCloseIsRecognized(_ turn: String) {
    #expect(UserOrder.gives(.close, in: turn))
}

@Test(arguments: [
    "don't close it", "don’t close it", "should I close it?", "did you close it", "what happens if I close it",
    "close it once the tests pass", "close it, wait, no", "it is slow", "close api when the tests pass",
    "close api as soon as it is done", "you shouldn't close api", "you should not close api", "I didn't say close api",
    "no need to close api", "no close api", "can I close api?", "hmm, should I close api?",
    "should we stop and close api",
    "do I stop it and close api", "close api?", "as soon as it is done, close api", "should the tests pass, close api",
    "he said close api", "It says: close api.", "It says, \"close api\"", "I'll close api", "let me close api",
    "close api in ten minutes", "close api in a bit", "close api or codex", "Close api. Actually no.",
    "can you not close api",
    "you can't close api", "we cannot close api", "tomorrow close api", "I think we can close api", "the close button",
])
func anythingLessThanAnOrderToCloseIsNotOne(_ turn: String) {
    #expect(!UserOrder.gives(.close, in: turn))
}

@Test func otherOrdersAreRecognizedByTheirOwnVerb() {
    #expect(UserOrder.gives(.interrupt, in: "stop Claude"))
    #expect(UserOrder.gives(.interrupt, in: "Press escape."))
    #expect(UserOrder.gives(.start, in: "Uh, create a session in PocketShell project"))
    #expect(UserOrder.gives(.approve, in: "Go ahead and approve it."))
    #expect(!UserOrder.gives(.approve, in: "Yes, what is api asking?"))
    #expect(!UserOrder.gives(.close, in: "stop Claude"))
    #expect(!UserOrder.gives(.start, in: "Open a Claude session. Stop."))
    #expect(!UserOrder.gives(.start, in: "Open a Claude session. Cancel that."))
}

@MainActor
private func toolbox(_ turns: [String]) async throws -> (AgentToolbox, () -> [String]) {
    let list = try fixture("list-agents.txt")
    let sent = Sent()
    let box = AgentToolbox(
        io: .init(
            exec: { command in
                if command.contains("list-panes") { return list }
                if command.contains("capture-pane") { return "✻ Thinking… (12s · esc to interrupt)\n> \n" }
                sent.commands.append(command)
                return ""
            },
            focus: { _ in true },
            current: { CurrentTarget(tmuxSession: "work", windowIndex: 2, windowID: "@7") },
            tmuxSession: { "work" }, sleep: { _ in }))
    await box.listAgents()
    sent.commands = []
    box.spokenTurns = turns
    return (box, { sent.commands })
}

private final class Sent {
    var commands: [String] = []
}

@MainActor
@Test func anOrderedCloseIsAnnouncedAndAnUnorderedOneIsAsked() async throws {
    let call = ToolCall(id: "1", name: "close_agent", arguments: #"{"agent":"api"}"#)
    let (ordered, sent) = try await toolbox(["close claude in api"])
    #expect(await ordered.call(call).contains(#""announcement":"Closing Claude in api.""#))
    #expect(ordered.gate.pending?.announced == true && sent().isEmpty)
    for turn in ["is api still running", "close the codex one", "close api after the tests"] {
        let (box, sent) = try await toolbox([turn])
        #expect(await box.call(call).contains("needs_confirmation"), "\(turn)")
        #expect(box.gate.pending?.announced == false && sent().isEmpty, "\(turn)")
    }
}

@MainActor
@Test func anOrderedStartRunsAtOnceAndAsksOnlyForAMissingDetail() async throws {
    let call = ToolCall(id: "1", name: "start_agent", arguments: #"{"kind":"codex"}"#)
    let (box, sent) = try await toolbox(["create a session in the api project"])
    #expect(await box.call(call).contains("Claude or Codex?"))
    #expect(box.gate.pending == nil && sent().isEmpty)
    box.spokenTurns = ["create a session in the api project", "Claude session."]
    let claude = ToolCall(id: "2", name: "start_agent", arguments: #"{"kind":"claude"}"#)
    #expect(await box.call(claude).contains("Started Claude."))
    #expect(sent().count == 1)
    let (idle, untouched) = try await toolbox(["codex is good at this"])
    #expect(await idle.call(call).contains("needs_confirmation"))
    #expect(untouched().isEmpty)
}

@MainActor
@Test(arguments: ["/clear", "/compact"])
func aSessionCommandIsAcknowledgedSeparatelyFromTheFollowUp(_ command: String) async throws {
    let (box, sent) = try await toolbox(["Tell the api agent to \(command.dropFirst()) then check the tests."])
    let call = ToolCall(id: "1", name: "send_prompt", arguments: AgentToolbox.json(["agent": "api", "text": command]))
    let result = await box.call(call)
    #expect(AgentToolbox.acknowledgement(result) == "Sent the \(command.dropFirst()) command.")
    #expect(result.contains(#""agent_id":"tmux:%3""#))
    #expect(sent().count == 1)
}

@MainActor
@Test func aRiskyInstructionInTheUsersWordsIsAnnouncedBeforeItIsSent() async throws {
    let (box, sent) = try await toolbox(["tell claude to deploy billing"])
    let result = await box.call(
        ToolCall(id: "1", name: "send_prompt", arguments: #"{"agent":"api","text":"Deploy Billing"}"#))
    #expect(result.contains("Telling Claude in api: Deploy Billing."))
    #expect(sent().isEmpty)
}

@MainActor
@Test func anOldAnswerIsNotReadAsTheReplyToANewPrompt() throws {
    var agent = try #require(HostAgents.parse(try fixture("list-agents.txt")).first)
    let sentAt = Date(timeIntervalSince1970: 1_798_396_000)
    func outcome(_ turn: AgentTurn) throws -> ReplyTracker.Outcome {
        var tracker = ReplyTracker()
        tracker.delivered(agentID: agent.id, text: "What's going on?", isPrompt: true, at: 1, date: sentAt)
        agent.status = .busy
        _ = tracker.update([agent], present: [agent.id])
        agent.status = .idle
        _ = tracker.update([agent], present: [agent.id])
        let check = try #require(tracker.update([agent], present: [agent.id]).first)
        return tracker.resolve(check, turns: [turn])
    }
    let old = AgentTurn(prompt: "", final: "Implemented the header.", time: "2026-12-24T18:08:28.554Z")
    guard case .unread = try outcome(old) else { return #expect(Bool(false), "a three-day-old answer was read") }
    let new = AgentTurn(prompt: "", final: "Still testing.", time: sentAt.addingTimeInterval(4).ISO8601Format())
    guard case .ready(let reply) = try outcome(new) else { return #expect(Bool(false), "the new answer was lost") }
    #expect(reply.answer == "Still testing.")
}

@MainActor
@Test func aSessionWithoutAKindIsAskedForAndANewTabOpensAtOnce() async throws {
    var opened = 0
    let sessions = SessionToolbox(
        io: .init(
            exec: { _ in "" }, tabs: { [] },
            newTab: { _, _ in
                opened += 1
                return true
            }))
    let (box, _) = try await toolbox(["create a session here"])
    box.sessions = sessions
    let call = ToolCall(id: "1", name: "new_session", arguments: #"{"kind":"shell_tab"}"#)
    #expect(await box.call(call).contains("Claude, Codex, or a plain shell?"))
    #expect(opened == 0 && box.gate.pending == nil)
    box.spokenTurns = ["open a new tab"]
    #expect(await box.call(call).contains("Opened."))
    #expect(opened == 1)
}

@MainActor
@Test(arguments: [
    ["Open a new Claude session.", "No, don't start Codex."], ["New Codex is out."],
    ["Another Claude is already running, Codex too."], ["Open a Claude session.", "Codex is nice."],
    ["Open a session.", "Thanks.", "Codex."], ["Open a session.", "Is Codex any good?"],
    ["Open a session.", "What does Codex cost"], ["Open a session.", "Not Codex."],
])
func aStartNobodyOrderedIsAsked(_ turns: [String]) async throws {
    let (box, sent) = try await toolbox(turns)
    let result = await box.call(ToolCall(id: "1", name: "start_agent", arguments: #"{"kind":"codex"}"#))
    #expect(result.contains("needs_confirmation"), "\(result)")
    #expect(sent().isEmpty)
}

@Test func onlyAPlainYesRunsAnAnnouncedActionEarly() {
    func runs(_ text: String, _ action: AgentAction) -> Bool {
        var gate = ConfirmationGate()
        gate.hold(action, question: "q", announced: true)
        if case .confirmed = gate.resolve(userTurn: text) { return true }
        return false
    }
    let close = AgentAction.close(agentID: "a")
    let first = AgentAction.choose(
        agentID: "a", choice: PromptChoice(action: .select, numbers: [1], labels: ["Yes"], question: "Proceed?"))
    for text in ["Yes.", "OK, go ahead.", "yes please, close it", "All right.", "Uh, yeah, do it."] {
        #expect(runs(text, close), "\(text)")
    }
    #expect(runs("the first one", first) && runs("yes, option one", first))
    for text in [
        "OK, abort.", "Okay, hang on.", "All right, forget it.", "Okay, leave it.", "Okay, interrupt it.",
        "yes but later", "okay, what does that do", "right, the other one", "yes 3",
    ] {
        #expect(!runs(text, close), "\(text)")
        #expect(!runs(text, first), "\(text)")
    }
}

@Test func soundsGoodAcceptsOnlyAnAnnouncedMessageAndNoQualifiers() {
    let message = AgentAction.sendPrompt(agentID: "one", text: "The login works.")
    func confirmed(_ text: String, _ action: AgentAction) -> Bool {
        var gate = ConfirmationGate()
        gate.hold(action, question: "Telling the agent.", announced: true)
        if case .confirmed = gate.resolve(userTurn: text) { return true }
        return false
    }
    #expect(confirmed("Sounds good.", message))
    for text in ["Sounds good, wait.", "Sounds good?", "Sounds good but don't send.", "No, sounds good."] {
        #expect(!confirmed(text, message))
    }
    #expect(!confirmed("Sounds good.", .close(agentID: "one")))
    #expect(!confirmed("Sounds good.", .key(agentID: "one", key: .enter)))
    #expect(!confirmed("Sounds good.", .sendPrompt(agentID: "one", text: "Deploy now.")))
    #expect(!confirmed("Sounds good.", .session(.send(target: "shell", text: "ls", enter: true))))
}

@Test func aCorrectionByNumberDeclinesTheAnnouncedChoice() throws {
    let prompt = try #require(InteractivePrompt.read(try fixture("claude-permission.screen.txt")))
    func resolve(_ text: String, held: Int, prompt: InteractivePrompt?) -> ConfirmationGate.Resolution {
        var gate = ConfirmationGate()
        gate.hold(
            .choose(
                agentID: "a",
                choice: PromptChoice(action: .select, numbers: [held], labels: ["Yes"], question: "Proceed?")),
            question: "q", announced: true, prompt: prompt)
        return gate.resolve(userTurn: text)
    }
    for text in [
        "3.", "Okay, 3.", "Okay, the second one.", "Yes, the third one.", "All right, the last one.", "OK, option 2.",
        "ok two", "2nd", "yes, 12",
    ] {
        guard case .declined = resolve(text, held: 1, prompt: prompt) else {
            Issue.record("\(text) ran option 1")
            continue
        }
    }
    for (text, held) in [("yes, option one", 1), ("the first one", 1), ("Okay, 1.", 1), ("yes, the last one", 3)] {
        guard case .confirmed = resolve(text, held: held, prompt: prompt) else {
            Issue.record("\(text) did not run option \(held)")
            continue
        }
    }
    guard case .declined = resolve("yes, the last one", held: 1, prompt: nil) else {
        return #expect(Bool(false), "the last row is unknown")
    }
}

@Test func onlyTheOptionsOwnPhraseOrRowConfirmsALastingChoice() throws {
    let prompt = try #require(InteractivePrompt.read(try fixture("claude-permission.screen.txt")))
    let lasting = try #require(prompt.options.first { $0.number == 2 })
    let choice = PromptChoice(action: .select, numbers: [2], labels: [lasting.label], question: prompt.question)
    func resolve(_ text: String, announced: Bool) -> Bool {
        var gate = ConfirmationGate()
        gate.hold(.choose(agentID: "a", choice: choice), question: "q", announced: announced, prompt: prompt)
        if case .confirmed = gate.resolve(userTurn: text) { return true }
        return false
    }
    for text in [
        "Don't do it.", "OK, don't.", "Okay, don't do it.", "Don't proceed.", "Don't allow it.", "Don't push.",
        "One second.", "OK, one second.", "a second", "no", "yes but don't push",
    ] {
        #expect(!resolve(text, announced: true), "announced: \(text)")
        #expect(!resolve(text, announced: false), "asked: \(text)")
    }
    for text in ["Yes.", "yes, don't ask again", "don't ask again", "the second one", "yes, option 2", "2"] {
        #expect(resolve(text, announced: true), "announced: \(text)")
        #expect(resolve(text, announced: false), "asked: \(text)")
    }
}

@Test func anAnswerToAMessageABusyAgentTookIntoAnOldTurnIsNotOld() throws {
    let sent = try Date("2026-12-28T12:00:00Z", strategy: .iso8601)
    let line = { (time: String, type: String, content: String) in
        #"{"type":"\#(type)","timestamp":"\#(time)","message":{"role":"\#(type)","content":\#(content)}}"#
    }
    let turns = AgentTranscript.claudeTurns(
        try [
            line("2026-12-28T11:30:00.000Z", "user", #""Build it.""#),
            line("2026-12-28T12:01:00.000Z", "assistant", #"[{"type":"text","text":"Also done."}]"#),
        ].map { try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) })
    let turn = try #require(turns.last)
    #expect(!ReplyTracker.isOlder(turn, than: sent))
    #expect(ReplyTracker.isOlder(turn, than: sent.addingTimeInterval(600)))
}

private let ordered = AgentAction.sendPrompt(agentID: "a", text: "Look at the slow start.")

@Test(arguments: [
    "Okay, let's, uh, let's check other, uh, threads.", "What is Codex doing?", "Show me the other tab.",
    "The build is not green, can you look at it?", "Why is the test agent not working?", "Thanks, and the others?",
    "Tell Codex to stop the server.", "Tell Codex not to touch the tests.", "Tell it to delete the old files.",
    "Ask Codex to wait.", "Can you tell me why the build is not green?", "Why haven't you sent it yet?",
    "I can't see the other tabs from here.",
])
func unrelatedWordsKeepAnOrderedMessageButCancelWhatIsHardToUndo(_ turn: String) {
    var gate = ConfirmationGate()
    gate.hold(ordered, question: "Telling Claude: Look at the slow start.", announced: true)
    guard case .kept = gate.resolve(userTurn: turn) else { return #expect(Bool(false), "the message was lost") }
    #expect(gate.dropRefused(turn).isEmpty)
    #expect(gate.pending == nil, "no yes sends it before it is announced again")
    #expect(gate.raise()?.action == ordered)
    for action in [
        .close(agentID: "a"), .key(agentID: "a", key: .esc), .sendPrompt(agentID: "a", text: "Push the branch."),
    ] as [AgentAction] {
        var gate = ConfirmationGate()
        gate.hold(action, question: "Closing Claude.", announced: true)
        guard case .declined = gate.resolve(userTurn: turn) else { return #expect(Bool(false), "\(action)") }
        #expect(gate.pending == nil && gate.waiting.isEmpty)
    }
}

@Test(arguments: [
    "No.", "Wait.", "Later.", "Leave it.", "Okay, stop.", "Never mind.", "Hold on, not that one, please, thank you.",
    "Can you not send it to them yet?", "Okay, please don't do that before I looked at it.", "I mean the other Claude.",
    "That isn't right.", "I didn't say that.", "That isn't what I want.", "You can't send that.", "We won't need that.",
    "Withdraw that.", "Ask me again later.", "Tell Claude never mind.", "Delete that message.", "Delete it.",
    "Remove that message.", "Ignore that.",
    "Get rid of that message.",
    "I take that back.", "One second.", "Give me a minute.", "Let me think about it first.",
    "Actually, tell it to use the staging server instead.", "Oh, that's not right, it was the second one.",
])
func aRefusalOrACorrectionDropsAnOrderedMessage(_ turn: String) {
    var gate = ConfirmationGate()
    gate.hold(ordered, question: "Telling Claude: Look at the slow start.", announced: true)
    guard case .declined = gate.resolve(userTurn: turn) else { return #expect(Bool(false), "\(turn)") }
    #expect(gate.pending == nil && gate.waiting.isEmpty)
}

@Test func aRefusalThatNamesTheMessageDropsWaitingMessagesButNotForAPendingOne() {
    let other = AgentAction.sendPrompt(agentID: "b", text: "Read the notes.")
    func gate(pending: AgentAction?) -> ConfirmationGate {
        var gate = ConfirmationGate()
        gate.hold(ordered, question: "Telling Claude: Look at the slow start.", announced: true)
        gate.setAside()
        if let pending { gate.hold(pending, question: "Next.", announced: true) }
        return gate
    }
    for pending in [nil, AgentAction.close(agentID: "b")] {
        var gate = gate(pending: pending)
        #expect(gate.dropRefused("No.").isEmpty && gate.dropRefused("What is it doing?").isEmpty)
        #expect(gate.dropRefused("Don't send that message to Claude.").map(\.action) == [ordered])
        #expect(gate.waiting.isEmpty)
    }
    var both = gate(pending: other)
    #expect(both.dropRefused("Don't send that message.").isEmpty, "it means the one just announced")
    #expect(both.dropRefused("Don't send any of them.").count == 1)
    var asked = gate(pending: nil)
    asked.hold(.sendPrompt(agentID: "b", text: "Push it."), question: "It also says push. Send it?")
    #expect(asked.dropRefused("Don't send it.").isEmpty, "it answers the question")
    #expect(asked.waiting.map(\.action) == [ordered])
}

@MainActor
@Test func aSecondOrderSetsAMessageAsideAndANewerMessageToTheSameAgentReplacesIt() async throws {
    let written = #"{"agent":"api","text":"Startup got slow after the last change.","gist":"Startup is slow."}"#
    let write = ToolCall(id: "1", name: "send_prompt", arguments: written)
    let (box, sent) = try await toolbox(["tell claude in api about this, then close claude in api"])
    #expect(await box.call(write).contains("announced"))
    let message = try #require(box.gate.pending)
    _ = await box.call(ToolCall(id: "2", name: "close_agent", arguments: #"{"agent":"api"}"#))
    #expect(box.gate.pending?.action != message.action && box.gate.waiting == [message])

    box.spokenTurns = ["tell claude to run the tests"]
    let result = await box.call(
        ToolCall(id: "3", name: "send_prompt", arguments: #"{"agent":"api","text":"Run the tests"}"#))
    #expect(sent().count == 1)
    #expect(box.gate.waiting.isEmpty)
    #expect(result.contains("replaced_unsent") && result.contains("Startup got slow"))
}

@MainActor
@Test func announcementsUseTheShortestTitleNoOtherAgentShares() throws {
    var agents = Array(try HostAgents.parse(fixture("list-agents.txt")).prefix(3))
    try #require(agents.count == 3)
    agents[0].title = "BILLING-EXPORT-REVIEW-FLOW for the monthly report"
    agents[1].title = "Search index rebuild after the move"
    agents[2].title = "Search index cleanup of old rows"
    #expect(
        agents.map { $0.shortName(among: agents) }
            == agents.map(\.kind.displayName).enumerated().map {
                $1 + [" billing export", " search index rebuild", " search index cleanup"][$0]
            })
    agents[2].title = agents[1].title
    #expect(agents[1].shortName(among: agents) == agents[1].spokenName, "two agents share the whole title")
    agents[0].title = "Docs"
    #expect(agents[0].shortName(among: agents) == agents[0].spokenName)
}
