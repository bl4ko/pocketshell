@preconcurrency import AVFoundation
import Foundation
import Testing
import VoiceKit

@testable import BrainKit

/// A GPT-Live server that answers every text the app wants read with the scripted words and their sound.
private final class ScriptedLive: SonioxSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(words: String, seconds: Double)]
    private var texts: [String] = []
    private let (inbox, feed) = AsyncStream<SocketMessage>.makeStream()

    init(_ answers: [(words: String, seconds: Double)]) { self.answers = answers }

    var read: [String] { lock.withLock { texts } }

    func send(_ message: SocketMessage) async throws {
        guard case .text(let text) = message else { return }
        if text.contains("session.start") { feed.yield(.text(#"{"type":"session.started"}"#)) }
        guard text.contains("<say>") else { return }
        let answer = lock.withLock {
            texts.append(text)
            return answers.isEmpty ? nil : answers.removeFirst()
        }
        if let answer { talk(answer.words, answer.seconds) }
    }

    func talk(_ words: String, _ seconds: Double) {
        feed.yield(.text(#"{"type":"session.output_transcript.delta","delta":"\#(words)"}"#))
        // The real server never stops sending silence, so this is longer than every pause the voice waits for.
        for (value, seconds) in [(Int16(6000), seconds), (0, 1)] {
            let samples = [Int16](repeating: value, count: Int(seconds * 24000))
            let audio = samples.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
            feed.yield(.text(#"{"type":"session.output_audio.delta","delta":"\#(audio)"}"#))
        }
    }

    func receive() async throws -> SocketMessage {
        for await message in inbox { return message }
        throw URLError(.networkConnectionLost)
    }

    func close() { feed.finish() }
}

private final class InstantLine: AudioLine, @unchecked Sendable {
    func schedule(_ buffer: AVAudioPCMBuffer, completion: @escaping @Sendable () -> Void) -> Bool {
        completion()
        return true
    }

    func stop() {}
}

let nothing: [BrainStreamEvent] = [.text("NOTH"), .text("ING"), .finished("stop")]
private let close = ToolCall(id: "c1", name: "close_agent", arguments: #"{"agent":"api"}"#)

/// The brain with the real `LiveVoice`. Its model wants to close Claude in api after the first phrase.
@MainActor
private final class LiveCallRig {
    let server: ScriptedLive
    let ears = RecordingEars()
    var time: TimeInterval = 100
    var commands: [String] = []
    private(set) var voice: LiveVoice!
    private(set) var brain: VoiceBrain!

    init(_ answers: [(words: String, seconds: Double)], thinking: Duration = .zero) async throws {
        let list = try fixture("list-agents.txt")
            .replacingOccurrences(of: "✻ Migrating… (12s · ↓ 1.2k tokens · esc to interrupt)", with: "")
            .replacingOccurrences(of: #""status":"busy""#, with: #""status":"idle""#)
        let line = InstantLine()
        let server = ScriptedLive(answers)
        self.server = server
        voice = LiveVoice(
            apiKey: "k", connect: { _, _ in server }, tickInterval: .milliseconds(5),
            clock: { [weak self] in self?.time ?? 0 }, line: { line })
        let toolbox = AgentToolbox(
            io: .init(
                exec: { [weak self] command in
                    if command.contains("list-panes") { return list }
                    self?.commands.append(command)
                    return ""
                },
                focus: { _ in true }, current: { CurrentTarget(tmuxSession: "work", windowIndex: 2, windowID: "@7") },
                sleep: { _ in }))
        let replies = [[.toolCalls([close]), .finished("tool_calls")]] + Array(repeating: nothing, count: 6)
        brain = VoiceBrain(
            hostID: "h", hostName: "devbox", ears: ears, mouth: voice,
            model: ScriptedModel(replies.map { .success($0) }, delay: thinking), toolbox: toolbox,
            audio: .init(start: { [voice] in voice?.start() }, stop: { [voice] in voice?.shutdown() }),
            pollInterval: .seconds(60), tickInterval: .milliseconds(5), clock: { [weak self] in self?.time ?? 0 })
        brain.live = voice
        await brain.start()
        #expect(await eventually { self.voice.isLive && !toolbox.agents.isEmpty })
        commands = []
    }

    isolated deinit { brain.end() }

    var held: PendingConfirmation? { brain.toolbox.gate.pending }

    func pass(_ seconds: Double) async {
        for _ in 0..<Int((seconds / 0.2).rounded()) {
            time += 0.2
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    func say(_ text: String) async {
        ears.partial(text)
        time += 0.5
        ears.phrase(text)
        try? await Task.sleep(for: .milliseconds(40))
    }
}

@MainActor
@Test func anActionRunsOnlyAfterTheLiveVoiceSaidItsAnnouncement() async throws {
    func closes(_ answers: [(words: String, seconds: Double)]) async throws -> Bool {
        let rig = try await LiveCallRig(answers)
        rig.ears.phrase("close claude in api")
        #expect(await eventually { !rig.server.read.isEmpty })
        await rig.pass(8)
        return !rig.commands.isEmpty
    }
    #expect(try await closes([("Closing Claude in api.", 1.5)]))
    for other in ["Do you want me to keep Claude in api?", "I am not closing Claude in api."] {
        #expect(try await !closes([(other, 2), (other, 2), (other, 2)]), "\(other)")
    }
    #expect(
        try await !closes([("Closing Claude in api.", 0.1), ("Closing Claude in api.", 0.1)]), "nobody heard it")
}

@MainActor
@Test func aYesToTheLiveVoiceDoesNotConfirmAQuestionNobodyHeard() async throws {
    for yes in ["Yes.", "Yeah."] {
        let rig = try await LiveCallRig(
            [("Should I close Claude in api?", 0.1), ("Should I close Claude in api?", 2)],
            thinking: .milliseconds(100))
        rig.ears.phrase("what is claude in api doing")
        rig.server.talk("Shall I tell you more?", 1.5)
        #expect(await eventually { rig.voice.isSpeaking })
        #expect(await eventually { rig.held != nil && rig.server.read.count == 1 }, "the app takes over")
        await rig.say(yes)
        #expect(rig.commands.isEmpty, "\(yes)")
        #expect(rig.held != nil, "it is asked again")
        await rig.pass(1.6)
        #expect(rig.server.read.count == 2)
        await rig.say("Yes.")
        #expect(await eventually { !rig.commands.isEmpty }, "now the user heard the question")
    }
}

@MainActor
@Test func aYesToOtherWordsThanTheAnnouncementRunsNothing() async throws {
    let other = "Do you want me to keep Claude in api?"
    let rig = try await LiveCallRig([(other, 2), ("Closing Claude in api.", 1.5)])
    rig.ears.phrase("close claude in api")
    #expect(await eventually { rig.server.read.count == 1 })
    await rig.pass(1)
    await rig.say("Yes.")
    #expect(rig.commands.isEmpty)
    #expect(rig.held?.announced == true)
    await rig.pass(3)
    #expect(rig.server.read.count == 2)
    #expect(rig.commands.isEmpty, "the stop window of the second try is still open")
    await rig.pass(4)
    #expect(!rig.commands.isEmpty, "the order runs after its announcement")
}

@MainActor
@Test func aYesAfterNewerWordsOfTheLiveVoiceIsNotForTheHeldQuestion() async throws {
    let question = "Should I close Claude in api?"
    let rig = try await LiveCallRig([(question, 2), (question, 2)])
    rig.ears.phrase("what is claude in api doing")
    #expect(await eventually { rig.server.read.count == 1 })
    await rig.pass(1.6)
    rig.ears.partial("uh")
    rig.ears.partial("")
    rig.server.talk("Shall I tell you more?", 1.5)
    try? await Task.sleep(for: .milliseconds(40))
    await rig.pass(1)
    await rig.say("Yes.")
    #expect(rig.commands.isEmpty)
    await rig.pass(1.6)
    #expect(rig.server.read.count == 2)
    await rig.say("Yes.")
    #expect(await eventually { !rig.commands.isEmpty })
}

@MainActor
@Test func wordsOfTheLiveVoiceAfterTheQuestionOfTheAppAreNotHeard() async throws {
    let rig = try await LiveCallRig([("Should I close Claude in api?", 2)])
    rig.ears.phrase("what is claude in api doing")
    #expect(await eventually { rig.server.read.count == 1 })
    await rig.pass(1.6)
    #expect(await eventually { !rig.voice.isSpeaking })
    rig.server.talk("Shall I tell you more?", 1.5)
    await rig.pass(1)
    #expect(!rig.voice.isSpeaking)
    #expect(rig.brain.caption?.text.contains("tell you more") == false)
    await rig.say("Yes.")
    #expect(await eventually { !rig.commands.isEmpty }, "the user heard only the question")
}

@MainActor
@Test func aQuickYesCountsButNotOneFromBeforeTheQuestion() async throws {
    for isEarly in [false, true] {
        let rig = try await LiveCallRig([("Should I close Claude in api?", 2)])
        rig.ears.phrase("what is claude in api doing")
        #expect(await eventually { rig.brain.outputLevel > 0 })
        try? await Task.sleep(for: .milliseconds(40))
        rig.time += 0.2
        rig.ears.partial("Yes.")
        rig.time += 0.5
        rig.ears.phrase("Yes.", start: isEarly ? rig.time - 3 : rig.time - 0.6, end: rig.time - 0.4)
        if isEarly {
            try? await Task.sleep(for: .milliseconds(100))
            #expect(rig.commands.isEmpty, "it was said before the question")
        } else {
            #expect(await eventually { !rig.commands.isEmpty })
        }
    }
}

@MainActor
@Test func aMisreadQuestionIsAskedAgainWithoutTheUser() async throws {
    let rig = try await LiveCallRig([
        ("I should not close Claude in api, should I close Claude in api?", 3), ("Should I close Claude in api?", 2),
    ])
    rig.ears.phrase("what is claude in api doing")
    #expect(await eventually { rig.server.read.count == 1 })
    await rig.pass(6)
    #expect(rig.server.read.count == 2)
    #expect(rig.commands.isEmpty)
    #expect(rig.held != nil)
}

@MainActor
final class FakeTalker: LiveTalker {
    var isLive = true
    var onDelegation: (() -> Void)?
    var isYielding = false
    var facts: [String] = []
    var wakes = 0
    var muted = false
    var chimes = 0
    var lag: TimeInterval = 0
    var onReport: (() -> Void)?

    func reportSpoken() { onReport?() }
    func share(_ facts: String) { self.facts.append(facts) }
    func wake() { wakes += 1 }
    func setMuted(_ on: Bool) { muted = on }
    func chime() { chimes += 1 }
}

@MainActor
private final class LiveBrainRig {
    let ears = RecordingEars()
    let mouth = StagedMouth()
    let talker = FakeTalker()
    let model: ScriptedModel
    var time: TimeInterval = 0
    var commands: [String] = []
    private(set) var brain: VoiceBrain!

    init(_ replies: [[BrainStreamEvent]], canShow: Bool = true) async throws {
        model = ScriptedModel(replies.map { .success($0) })
        let list = try fixture("list-agents.txt")
        let toolbox = AgentToolbox(
            io: .init(
                exec: { [weak self] command in
                    self?.commands.append(command)
                    return command.contains("list-panes") ? list : ""
                },
                focus: { _ in canShow },
                current: { CurrentTarget(tmuxSession: "work", windowIndex: 2, windowID: "@7") },
                sleep: { _ in }))
        brain = VoiceBrain(
            hostID: "host-1", hostName: "devbox", ears: ears, mouth: mouth, model: model, toolbox: toolbox,
            pollInterval: .seconds(60), tickInterval: .milliseconds(10), clock: { [weak self] in self?.time ?? 0 })
        brain.live = talker
        await brain.start()
        _ = await eventually { !self.talker.facts.isEmpty }
    }

    isolated deinit { brain.end() }

    var users: [String] { model.requests.last?.filter { $0.role == .user }.compactMap(\.content) ?? [] }
}

@MainActor
@Test func theBrainStaysSilentWhenTheLiveVoiceAnswers() async throws {
    let rig = try await LiveBrainRig([nothing, [.text("Hello."), .finished("stop")]])
    #expect(rig.model.requests.isEmpty)
    rig.ears.phrase("Tell me a joke.")
    #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
    #expect(rig.mouth.streamed.isEmpty)
    #expect(rig.model.requests[0].first?.content?.contains(BrainPrompt.live) == true)
    #expect(rig.brain.conversation.messages.allSatisfy { $0.content?.contains("NOTHING") != true })
    rig.mouth.onEvent?(.saying("Two agents walk in."))
    #expect(rig.brain.caption == .init(.brain, "Two agents walk in."))
    rig.mouth.onEvent?(.said("Two agents walk in."))
    rig.ears.phrase("and tell me what claude said")
    #expect(await eventually { rig.model.requests.count == 2 })
    #expect(rig.users.contains { $0.contains("The live voice said this to the user: «Two agents walk in.»") })
}

@MainActor
@Test func anUnverifiedPhoneSwitchCannotBeFollowedByADoneOrAnotherCommand() async throws {
    let focus = ToolCall(id: "f1", name: "focus_agent", arguments: #"{"agent":"api"}"#)
    let send = ToolCall(id: "s1", name: "send_prompt", arguments: #"{"text":"Run the tests."}"#)
    let rig = try await LiveBrainRig(
        [[.toolCalls([focus, send]), .finished("tool_calls")], [.text("Done."), .finished("stop")]],
        canShow: false)
    rig.ears.phrase("go to api and tell it to run the tests")
    #expect(await eventually { rig.mouth.finishes >= 2 })
    #expect(rig.mouth.streamed.contains("couldn't verify"))
    #expect(!rig.mouth.streamed.contains("Done.") && rig.talker.chimes == 0)
    #expect(!rig.commands.contains { $0.contains("send-keys") })
    let results = rig.brain.conversation.messages.filter { $0.role == .tool }
    #expect(results.count == 2 && results.last?.content?.contains("Cancelled") == true)
}

@MainActor
@Test func theLiveVoiceYieldsOnlyWhileTheAppOwnsTheAnswer() async throws {
    let focus = ToolCall(id: "f1", name: "focus_agent", arguments: #"{"agent":"api"}"#)
    let rig = try await LiveBrainRig([
        nothing, [.text("It fixed the login bug."), .finished("stop")],
        [.toolCalls([focus]), .finished("tool_calls")], [.text("Done."), .finished("stop")],
    ])
    rig.ears.phrase("how are you")
    #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
    #expect(!rig.talker.isYielding, "small talk belongs to the live voice")
    for (text, requests) in [("what did claude in api do", 2), ("go to claude in api", 4)] {
        rig.ears.phrase(text)
        #expect(!rig.talker.isYielding)
        #expect(await eventually { rig.model.requests.count == requests && rig.talker.isYielding }, "\(text)")
        rig.ears.partial("thanks")
        #expect(!rig.talker.isYielding, "the user talks again")
    }
}

@MainActor
@Test func aQuestionTheLiveVoiceHandsOverIsNotLeftWithoutAnAnswer() async throws {
    let rig = try await LiveBrainRig([nothing, [.text("It fixed the login bug."), .finished("stop")]])
    rig.ears.phrase("so what did it do")
    #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
    rig.time += 1
    rig.talker.onDelegation?()
    #expect(await eventually { rig.mouth.streamed == "It fixed the login bug." })
    #expect(rig.users.last == VoiceBrain.handedOverNote)
}

@MainActor
@Test func aQuestionTheLiveVoiceOnlyGreetedToIsAnsweredByTheBrain() async throws {
    for (said, asked) in [
        ("", "Hi, which agents are open?"), ("Hello.", "Tell me which agents are open."),
        ("Hey there! How can I help you today?", "Which agents are open? Thanks."),
    ] {
        let rig = try await LiveBrainRig([nothing, [.text("Two agents are open."), .finished("stop")]])
        rig.ears.phrase(asked)
        #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
        if !said.isEmpty {
            rig.mouth.onEvent?(.started)
            rig.mouth.onEvent?(.saying(said))
            rig.time += 5
            try await Task.sleep(for: .milliseconds(60))
            #expect(rig.model.requests.count == 1, "the live voice still talks")
            rig.mouth.onEvent?(.said(said))
            rig.mouth.onEvent?(.idle)
        }
        rig.time += VoiceBrain.answerWithin + 0.1
        #expect(await eventually { rig.mouth.streamed == "Two agents are open." }, "\(said)")
        #expect(rig.users.last == VoiceBrain.unansweredNote)
        #expect(rig.model.requests.count == 2)
    }
}

@MainActor
@Test func aQuestionTheLiveVoiceAnsweredGetsNoSecondAnswer() async throws {
    for said in ["Fifty-six.", "56.", "Hello. It is Tuesday."] {
        let rig = try await LiveBrainRig([nothing, [.text("Again."), .finished("stop")]])
        rig.ears.phrase("What is seven times eight?")
        #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
        rig.mouth.onEvent?(.started)
        rig.mouth.onEvent?(.saying(said))
        rig.mouth.onEvent?(.said(said))
        rig.mouth.onEvent?(.idle)
        rig.time += 10
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.model.requests.count == 1, "\(said)")
    }
}

@MainActor
@Test func onlyAFinishedQuestionIsAskedAgainAndOnlyOnce() async throws {
    for text in ["The build was slow today.", "Is it the.", "Okay.", "Hello?", "what", "Let's go, let's go."] {
        let rig = try await LiveBrainRig([nothing, nothing, nothing])
        rig.ears.phrase(text)
        #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
        rig.time += 10
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.model.requests.count == 1, "\(text)")
    }
    let rig = try await LiveBrainRig([nothing, nothing, nothing, nothing])
    rig.ears.phrase("Do you want tea?")
    #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
    rig.time += 2
    #expect(await eventually { rig.model.requests.count == 2 && rig.brain.phase == .listening })
    for _ in 0..<3 {
        rig.time += 10
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(rig.model.requests.count == 2, "a talk with somebody else stays unanswered")
    #expect(rig.mouth.streamed.isEmpty && !rig.talker.isYielding)
    #expect(!rig.brain.conversation.messages.contains(.user(VoiceBrain.unansweredNote)))
}

@MainActor
@Test func aHandoverWithoutAnAnswerDoesNotAskTheModelForever() async throws {
    let rig = try await LiveBrainRig(Array(repeating: nothing, count: 8))
    rig.ears.phrase("Which agents are open?")
    #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
    rig.talker.onDelegation?()
    #expect(await eventually { rig.model.requests.count == 3 && rig.brain.phase == .listening })
    for _ in 0..<3 {
        rig.time += 10
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(rig.model.requests.count == 3)
}

@MainActor
@Test func aSessionThatOpensDuringTheAnswerDoesNotAnswerToo() async throws {
    let rig = try await LiveBrainRig([[.text("Two agents are open."), .finished("stop")]])
    rig.talker.isLive = false
    rig.ears.phrase("Which agents are open?")
    #expect(await eventually { rig.mouth.streamed == "Two agents are open." })
    rig.talker.isLive = true
    #expect(rig.talker.isYielding)
}

@MainActor
@Test func anOrderAfterAGreetingThatWasAnsweredStandsAlone() async throws {
    let rig = try await LiveBrainRig([nothing, nothing])
    rig.ears.phrase("Good morning.")
    #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
    rig.mouth.onEvent?(.started)
    rig.mouth.onEvent?(.saying("Good morning."))
    rig.mouth.onEvent?(.idle)
    rig.time += 1
    rig.ears.phrase("Go to claude in api.")
    #expect(await eventually { rig.model.requests.count == 2 })
    #expect(rig.users.last == "Go to claude in api.")
}

@MainActor
@Test func onlyTheBrainAnswersQuestionsAboutAgents() {
    for prompt in [BrainPrompt.live, GPTLive.instructions] {
        #expect(prompt.contains("every question about agents, threads, sessions, or tabs, such as how many there are"))
        #expect(!prompt.contains("questions about those names"))
        #expect(!prompt.contains("questions that those facts"))
    }
}

@MainActor
@Test func anOrderSplitByAPauseIsHeardAsOneOrder() async throws {
    let rig = try await LiveBrainRig([nothing, nothing, nothing])
    rig.ears.phrase("tell claude to")
    #expect(await eventually { rig.model.requests.count == 1 && rig.brain.phase == .listening })
    rig.time += 1.5
    rig.ears.phrase("run the tests")
    #expect(await eventually { rig.model.requests.count == 2 && rig.brain.phase == .listening })
    #expect(rig.users.last == "tell claude to run the tests")
    rig.time += 10
    rig.ears.phrase("never mind")
    #expect(await eventually { rig.model.requests.count == 3 })
    #expect(rig.users.last == "never mind")
}

@MainActor
@Test func anOrderSendsAtOnceChimesAndSaysSentBeforeTheModelAnswersAgain() async throws {
    let call = ToolCall(id: "c1", name: "send_prompt", arguments: #"{"agent":"api","text":"Run the tests."}"#)
    let rig = try await LiveBrainRig([
        [.text("OK, asking."), .toolCalls([call]), .finished("tool_calls")], [.text("Done."), .finished("stop")],
    ])
    rig.ears.phrase("tell claude in api to run the tests")
    #expect(await eventually { rig.model.requests.count == 2 && rig.mouth.finishes >= 3 })
    #expect(rig.talker.chimes == 1)
    #expect(rig.mouth.streamed.contains("Sent."))
    #expect(!rig.mouth.streamed.contains("Done."))
}

@MainActor
@Test func aListeningSoundDoesNotStopTheLiveVoiceButAWordDoes() async throws {
    let rig = try await LiveBrainRig([])
    rig.mouth.speak("Claude finished and all tests pass.")
    rig.ears.partial("mm-hm")
    rig.ears.phrase("Mm-hm.")
    #expect(rig.mouth.stops == 0)
    #expect(rig.model.requests.isEmpty)
    rig.ears.partial("wait")
    #expect(rig.mouth.stops == 1)
}

@MainActor
@Test func aReplyTheUserInterruptsStaysInTheHistoryAndTheOldOrderDoesNotReturn() async throws {
    let rig = try await LiveBrainRig([
        [.text("The codex session is still working on the login test."), .finished("stop")], nothing,
    ])
    rig.ears.phrase("close the codex session when it is idle")
    #expect(await eventually { rig.mouth.streamed.hasPrefix("The codex session") })
    rig.talker.onReport = { [weak rig] in
        guard let rig else { return }
        rig.mouth.onEvent?(.heard("The codex session is", reply: rig.mouth.reply))
    }
    rig.ears.partial("what is")
    rig.talker.onReport = nil
    rig.ears.phrase("what is it doing")
    #expect(await eventually { rig.model.requests.count == 2 })
    #expect(rig.users.last == "what is it doing", "the old order is not part of the new turn")
    #expect(rig.model.requests[1].contains { $0.content == "The codex session is…" })
}

@MainActor
@Test func theWordNothingIsNeverSpokenAlsoNotBesideAToolCall() async throws {
    let call = ToolCall(id: "c1", name: "send_prompt", arguments: #"{"agent":"api","text":"Run the tests."}"#)
    let rig = try await LiveBrainRig([[.text("NOTHING"), .toolCalls([call]), .finished("tool_calls")], nothing])
    rig.ears.phrase("tell claude in api to run the tests")
    #expect(await eventually { rig.model.requests.count == 2 && rig.brain.phase != .thinking })
    #expect(rig.mouth.streamed == "Sent. ")
}

@MainActor
@Test func theLiveVoiceStopsListeningWhenVoiceModeOnlyDictates() async throws {
    let rig = try await LiveBrainRig([])
    let broken = FakeTalker()
    let brain = VoiceBrain(
        hostID: "h", hostName: "devbox", ears: RecordingEars(), mouth: StagedMouth(), model: nil,
        toolbox: rig.brain.toolbox)
    brain.live = broken
    await brain.start()
    #expect(broken.muted)
    brain.setMuted(true)
    brain.setMuted(false)
    #expect(broken.muted, "unmuting dictates, it does not talk")
    brain.end()
}

@MainActor
@Test func muteFactsAndHistoryReachTheLiveVoiceWithoutAppNotes() async throws {
    let rig = try await LiveBrainRig([[.text("It is done."), .finished("stop")]])
    #expect(rig.talker.facts.last?.hasPrefix("Agents now: ") == true)
    rig.brain.setMuted(true)
    #expect(rig.talker.muted)
    rig.brain.setMuted(false)
    rig.ears.phrase("what did codex do")
    #expect(await eventually { rig.brain.liveHistory.count == 2 })
    #expect(
        rig.brain.liveHistory == [
            .init(isUser: true, text: "what did codex do"), .init(isUser: false, text: "It is done."),
        ])
}

@Test func theReasoningEffortIsSentOnlyWhenSet() throws {
    let url = try #require(URL(string: "https://brain.test/v1"))
    var client = OpenAIChatClient(baseURL: url, apiKey: "", model: "m")
    #expect(try !String(decoding: client.request([], tools: []).httpBody ?? Data(), as: UTF8.self).contains("effort"))
    client.effort = "none"
    #expect(
        try String(decoding: client.request([], tools: []).httpBody ?? Data(), as: UTF8.self)
            .contains(#""reasoning_effort":"none""#))
}

@MainActor
@Test func roomNoiseWithoutAWordNeitherStopsTheVoiceNorStartsATurn() async throws {
    let rig = try await LiveBrainRig([nothing])
    rig.mouth.speak("Claude finished and all tests pass.")
    rig.ears.partial(".")
    rig.ears.phrase("...")
    #expect(rig.mouth.stops == 0)
    #expect(rig.mouth.isSpeaking)
    #expect(rig.model.requests.isEmpty)
    rig.ears.partial("Stop")
    #expect(rig.mouth.stops == 1)
}
