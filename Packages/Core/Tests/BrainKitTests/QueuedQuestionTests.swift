import Foundation
import MonitorKit
import Testing
import TmuxKit

@testable import BrainKit

private let access = (
    title: "May I use the `deploy` role once to add a dedicated archive bucket?",
    options: ["Yes, only the archive bucket", "Keep the read-only role"]
)
private let name = (title: "What should the archive bucket be called?", options: [String]())
private let region = (title: "Which region should it use?", options: ["Ljubljana", "Frankfurt", "Helsinki"])

@MainActor
private final class FakeClock {
    var now: TimeInterval = 0
}

@MainActor
private func toolbox(_ pane: FakePane, turns: [String]? = nil) async -> AgentToolbox {
    let box = AgentToolbox(io: .init(exec: { pane.exec($0) }, focus: { _ in true }, sleep: { _ in }))
    await box.listAgents()
    box.spokenTurns = turns
    box.noteUserTurn()
    return box
}

@MainActor
private func answer(_ box: AgentToolbox, _ arguments: String) async throws -> [String: Any] {
    let result = await box.call(ToolCall(id: "1", name: "answer_question", arguments: arguments))
    return try #require(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
}

@MainActor
@Test func aQueuedQuestionIsListedWithItsOptionsWithoutPressingAKey() async throws {
    let pane = FakeCodexQueue([access, region])
    let agent = try #require(await toolbox(pane).agents.first)
    #expect(agent.status == .waiting)
    #expect(agent.prompt?.question == "May I use the deploy role once to add a dedicated archive bucket?")
    #expect(agent.prompt?.choices.map(\.label) == access.options)
    #expect(pane.inputs.isEmpty)
}

@MainActor
@Test func aQueuedQuestionIsAnsweredWhileCodexKeepsWorking() async throws {
    let pane = FakeCodexQueue([access])
    let box = await toolbox(pane, turns: ["the first one"])
    let announced = try await answer(box, #"{"agent":"api","option":"1"}"#)
    #expect(announced["status"] as? String == "announced", "it grants the deploy role")
    #expect(pane.inputs.isEmpty)
    let done = await box.perform(try #require(box.gate.pending).action)
    #expect(AgentToolbox.acknowledgement(done) == "Answered." && !done.contains("next"))
    #expect(pane.answers == [access.title: "Yes, only the archive bucket"])
    #expect(pane.pressedKeys == ["S-Left", "Enter"])
    #expect(!pane.interrupted)
}

@MainActor
@Test func answeringOneOfSeveralQueuedQuestionsReturnsToTheMainPromptAndNamesTheNext() async throws {
    let pane = FakeCodexQueue([access, name, region])
    pane.index = 2
    let box = await toolbox(pane, turns: ["keep the read-only role"])
    let first = try await answer(box, #"{"agent":"api","option":"keep the read-only role"}"#)
    #expect(pane.answers == [access.title: "Keep the read-only role"], "the queue reopened on its last question")
    #expect((first["next"] as? String)?.contains("What should the archive bucket be called?") == true)
    #expect(!pane.isOpen, "a later prompt must not land in the answer field")

    box.spokenTurns = ["archive 2026"]
    box.noteUserTurn()
    let second = try await answer(box, #"{"agent":"api","text":"archive 2026"}"#)
    #expect(second["done"] as? String == "Answered.")
    #expect(pane.answers[name.title] == "archive 2026")
    #expect(pane.open.map(\.title) == [region.title])
    #expect(!pane.isOpen && !pane.interrupted && pane.mainPrompt.isEmpty)
}

@Test func aQuestionWithoutOptionsIsSpokenWithoutAskingWhichOne() {
    let prompt = QueuedQuestions.prompt(title: name.title, options: [], at: .init(index: 1, total: 1))
    #expect(PromptSpeech.sentence(prompt, agent: "Codex in api") == "Codex in api asks: \(name.title)")
}

@MainActor
@Test func theOtherRowOfAQueuedQuestionTakesTheUsersWords() async throws {
    let pane = FakeCodexQueue([region])
    let box = await toolbox(pane, turns: ["use Vienna"])
    let result = try await answer(box, #"{"agent":"api","text":"Vienna"}"#)
    #expect(result["done"] as? String == "Answered.")
    #expect(pane.answers == [region.title: "Vienna"])
}

@MainActor
@Test func cancelSkipsAQueuedQuestionAndNeverInterruptsTheTurn() async throws {
    let pane = FakeCodexQueue([access, region])
    let box = await toolbox(pane)
    let result = try await answer(box, #"{"agent":"api","action":"cancel"}"#)
    #expect(result["done"] as? String == "Cancelled.")
    #expect(pane.skipped == [access.title] && pane.answers.isEmpty)
    #expect(!pane.interrupted && !pane.isOpen && !pane.pressedKeys.contains("Escape"))
    #expect(await box.listAgents()?.first?.prompt?.question == region.title, "a skip leaves no trace in the file")
}

@MainActor
@Test func aTapAnswersAQueuedQuestionAndAStaleCardPressesNothingInTheMainPrompt() async throws {
    let pane = FakeCodexQueue([access, region])
    let box = await toolbox(pane)
    let card = try #require(box.agents.first?.prompt)
    let id = try #require(box.agents.first?.id)
    #expect(AgentToolbox.failure(await box.answerPrompt(agentID: id, number: 3, expected: card)) != nil)
    #expect(pane.inputs.isEmpty, "the free-text row needs words")
    #expect(AgentToolbox.failure(await box.answerPrompt(agentID: id, number: 2, expected: card)) == nil)
    #expect(pane.answers == [access.title: "Keep the read-only role"])

    #expect(AgentToolbox.failure(await box.answerPrompt(agentID: id, number: 1, expected: card)) != nil)
    #expect(pane.answers.count == 1 && !pane.isOpen && pane.mainPrompt.isEmpty)
    pane.open = []
    let keys = pane.inputs.count
    #expect(AgentToolbox.failure(await box.answerPrompt(agentID: id, number: 1, expected: card)) != nil)
    #expect(pane.inputs.count == keys)
}

@MainActor
@Test func aQueuedQuestionWithoutASessionFileIsShownBeforeItCanBeAnswered() async throws {
    let pane = FakeCodexQueue([access])
    pane.hasSessionFile = false
    let box = await toolbox(pane, turns: ["yes"])
    #expect(box.agents.first?.status == .waiting && box.agents.first?.prompt == nil)
    let shown = try await answer(box, #"{"agent":"api","option":"1"}"#)
    #expect(shown["status"] as? String == "not_answered")
    #expect((shown["question"] as? String)?.contains("1 Yes, only the archive bucket") == true)
    #expect(pane.answers.isEmpty && !pane.isOpen)
    let early = try await answer(box, #"{"agent":"api","option":"1"}"#)
    #expect(early["status"] as? String == "needs_confirmation", "the user has not heard it yet")
    box.noteUserTurn()
    let result = try await answer(box, #"{"agent":"api","option":"1"}"#)
    #expect(result["status"] as? String == "announced")
}

@MainActor
@Test func aNextQueuedQuestionIsNeverAnsweredBeforeTheUserHeardIt() async throws {
    let second = (title: "Do you want me to add the bucket?", options: ["Yes", "No"])
    let pane = FakeCodexQueue([region, second])
    let box = await toolbox(pane, turns: ["yes, the first one"])
    _ = try await answer(box, #"{"agent":"api","option":"1"}"#)
    #expect(pane.answers == [region.title: "Ljubljana"])
    for arguments in [#"{"agent":"api","option":"1"}"#, #"{"agent":"api","text":"the first one"}"#] {
        let result = try await answer(box, arguments)
        #expect(result["status"] as? String == "needs_confirmation")
    }
    #expect(pane.answers.count == 1)
}

@MainActor
@Test func aQuestionQueuedAfterAnAnswerReplacesTheOldOne() async throws {
    let pane = FakeCodexQueue([region])
    let box = await toolbox(pane, turns: ["Frankfurt"])
    _ = try await answer(box, #"{"agent":"api","option":"2"}"#)
    pane.ask(access)
    #expect(await box.listAgents()?.first?.prompt?.choices.map(\.label) == access.options)
    pane.press("S-Left")
    pane.press("Enter")
    #expect(await box.listAgents()?.first?.status == .busy)
    pane.ask(name)
    #expect(await box.listAgents()?.first?.prompt?.question == name.title)
}

@MainActor
@Test func aTapOnOneQueuedQuestionLetsTheNextOneBeSpoken() async throws {
    let pane = FakeCodexQueue([region, access])
    let mouth = StagedMouth()
    let clock = FakeClock()
    let box = AgentToolbox(io: .init(exec: { pane.exec($0) }, focus: { _ in true }, sleep: { _ in }))
    let brain = VoiceBrain(
        hostID: "host-1", hostName: "devbox", ears: RecordingEars(), mouth: mouth, model: ScriptedModel([]),
        toolbox: box, pollInterval: .seconds(60), tickInterval: .milliseconds(10), clock: { clock.now })
    defer { brain.end() }
    await brain.start()
    #expect(await eventually { !brain.waitingPrompts.isEmpty })
    clock.now = 1
    #expect(await eventually { mouth.spoken.count == 1 })
    #expect(mouth.spoken[0].contains(region.title))
    mouth.settle()
    await brain.answer(try #require(brain.waitingPrompts.first), option: 2)
    #expect(pane.answers == [region.title: "Frankfurt"])
    if let agents = await box.listAgents() { brain.noteAgents(agents) }
    clock.now = 10
    #expect(await eventually { mouth.spoken.count == 2 })
    #expect(mouth.spoken.last?.contains("May I use the deploy role once") == true)
}

@MainActor
@Test(arguments: ["S-Left", "Enter"])
func aBargeInNeverLeavesTheQueueOpenForTheNextPrompt(_ key: String) async throws {
    let pane = FakeCodexQueue([region, access])
    let box = await cancellableToolbox(pane)
    box.spokenTurns = ["Frankfurt"]
    box.noteUserTurn()
    await answer(box, pane, #"{"option":"2","agent":"api"}"#, interruptedAt: .key(key))
    #expect(!pane.isOpen)
    #expect(pane.answers == (key == "Enter" ? [region.title: "Frankfurt"] : [:]))
    #expect(box.handedOver.isEmpty, "the user did not hear the next question")

    let answered = pane.answers
    pane.isOpen = true
    box.spokenTurns = ["run the tests"]
    let sent = await box.call(
        .init(id: "2", name: "send_prompt", arguments: #"{"agent":"api","text":"run the tests"}"#))
    #expect(pane.answers == answered && !pane.isOpen)
    #expect(sent.contains("dropped its unanswered questions"))
    #expect(pane.commands.last?.contains("run the tests") == true)
}

@MainActor
@Test func aTypedAnswerTheUserContinuesIsNotSentAndDoesNotMixWithTheNext() async throws {
    let pane = FakeCodexQueue([name, access])
    let box = await cancellableToolbox(pane)
    box.spokenTurns = ["archive"]
    box.noteUserTurn()
    await answer(box, pane, #"{"text":"archive","agent":"api"}"#, interruptedAt: .text("archive"))
    #expect(pane.answers.isEmpty && !pane.isOpen)

    box.spokenTurns = ["archive 2026"]
    box.noteUserTurn()
    #expect(try await answer(box, #"{"text":"archive 2026","agent":"api"}"#)["done"] != nil)
    #expect(pane.answers == [name.title: "archive 2026"])
}

@MainActor
@Test func textAlreadyInTheAnswerFieldIsNeverSentWithTheAnswer() async throws {
    let pane = FakeCodexQueue([name])
    pane.typed = "draft"
    let box = await toolbox(pane, turns: ["archive"])
    #expect(try await answer(box, #"{"text":"archive","agent":"api"}"#)["error"] != nil)
    #expect(pane.answers.isEmpty && pane.typed == "draft")
}

@MainActor
@Test func twoTapsAtOnceGiveOneAnswer() async throws {
    let pane = FakeCodexQueue([region, access])
    let box = await cancellableToolbox(pane)
    let agent = try #require(box.agents.first)
    let card = try #require(agent.prompt)
    async let first = box.answerPrompt(agentID: agent.id, number: 1, expected: card)
    async let second = box.answerPrompt(agentID: agent.id, number: 1, expected: card)
    let failures = await [first, second].compactMap(AgentToolbox.failure)
    #expect(failures.count == 1)
    #expect(pane.answers == [region.title: "Ljubljana"])
    #expect(!pane.isOpen)
}

@Test func enterOnAnOpenQueuedQuestionNeedsConfirmation() async throws {
    let screen = await FakeCodexQueue.openScreen([region])
    let action = AgentAction.key(agentID: "a", key: .enter)
    #expect(SafetyPolicy.question(for: action, agent: nil, screen: screen) != nil)
}

@Test func escAsksBeforeItInterruptsACodexWithAQueuedQuestion() {
    let agent = BrainAgent(
        kind: .codex, name: "api", location: .tmux(session: "w", windowIndex: 0, windowID: "@1", paneID: "%3"),
        status: .waiting)
    let screen = "• Queued follow-up inputs\n  ? 1 question\n    ⇧← to answer\n\n› Ask Codex to do anything"
    #expect(
        SafetyPolicy.question(for: .key(agentID: agent.id, key: .esc), agent: agent, screen: screen)
            == "Should I interrupt Codex in api?")
}

@Test func herdrGetsItsOwnKeyNamesForTheQueue() {
    let agent = BrainAgent(
        kind: .codex, name: "api", location: .herdr(session: "default", paneID: "w1:p3", tabID: "t", workspaceID: "w1"),
        status: .waiting)
    let command = AgentControl.keysCommand(agent, [.shiftLeft, .shiftRight, .ctrlBracket])
    #expect(command.contains("agent send-keys 'w1:p3' shift+left shift+right ctrl+] "))
}

#if os(macOS)
    @Test func theQuestionsCommandReadsOpenQuestionsPastALongTranscript() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("psh queue \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = home.appendingPathComponent("sessions/2026")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        func asked(_ call: String, _ title: String) -> String {
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","id":"\#(call)","#
                + #""delivery":"async","questions":[{"title":"\#(title)","options":["Yes","No"]}]}}}"#
        }
        let reply =
            #"{"type":"response_item","payload":{"type":"message","id":"m","role":"user","content":[{"type":"input_text","#
            + #""text":"<send_user_message_question_reply>\n[{\"answer\":\"Yes\",\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\"c2\\\",0]\"}]\n"#
            + #"</send_user_message_question_reply>"}]}}"#
        let noise = Array(
            repeating: #"{"type":"response_item","payload":{"type":"function_call_output","output":"ok"}}"#, count: 3000
        )
        func said(_ text: String) -> String {
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"u","#
                + #""content":[{"type":"text","text":"\#(text)"}]}}}"#
        }
        let lines =
            [
                #"{"type":"session_meta","payload":{"cwd":"/src/api"}}"#, asked("c0", "From an earlier turn?"),
                #"{"type":"event_msg","payload":{"type":"task_started"}}"#, asked("c3", "Dropped by a prompt?"),
                said("check the logs"), asked("c1", "Still open?"),
            ] + noise + [
                asked("c2", "Answered already?"), reply,
                said(#"<send_user_message_question_reply>\n[]\n</send_user_message_question_reply>"#),
            ]
        try [lines[0], asked("d1", "One?"), asked("d2", "Two?")].joined(separator: "\n").write(
            to: sessions.appendingPathComponent("rollout-2.jsonl"), atomically: true, encoding: .utf8)
        try lines.joined(separator: "\n").write(
            to: sessions.appendingPathComponent("rollout-1.jsonl"), atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", AgentTranscript.questionsCommand(pid: nil, rootCommand: nil, cwd: "/src/api")]
        process.environment = ["HOME": home.path, "CODEX_HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(output.split(separator: "\n").count < 10)
        let open = try #require(AgentTranscript.queuedQuestions(output, count: 1))
        #expect(open.map(\.question) == ["Still open?"])
        #expect(open.first?.queued == .init(index: 1, total: 1))
        #expect(AgentTranscript.queuedQuestions(output, count: 2)?.map(\.question) == ["One?", "Two?"])
        #expect(AgentTranscript.queuedQuestions(output, count: 3) == nil)
        #expect(AgentTranscript.queuedQuestions(output + "\n" + output, count: 1) == nil, "two sessions could be it")
        let replyWithTrailingBracket =
            #"{"type":"response_item","payload":{"type":"message","id":"m2","role":"user","content":[{"type":"input_text","#
            + #""text":"<send_user_message_question_reply>\n[{\"answer\":\"Yes\",\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\"c1\\\",0]\"}]\n"#
            + #"</send_user_message_question_reply> note <later>"}]}}"#
        let trailing = [
            "@@psh-file:/tmp/rollout-3.jsonl",
            #"{"type":"session_meta","payload":{"cwd":"/src/api"}}"#,
            asked("c1", "Still open?"),
            replyWithTrailingBracket,
        ].joined(separator: "\n")
        #expect(AgentTranscript.queuedQuestions(trailing, count: 1) == nil)
    }
#endif
