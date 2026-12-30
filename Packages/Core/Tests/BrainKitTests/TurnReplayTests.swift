import Foundation
import Testing

@testable import BrainKit

/// Time that passes only when the test says so.
@MainActor
private final class CallTime {
    private(set) var now: TimeInterval = 0
    private var waiting: [(until: TimeInterval, resume: CheckedContinuation<Void, Never>)] = []

    func sleep(_ seconds: TimeInterval) async {
        let until = now + seconds
        await withCheckedContinuation { waiting.append((until, $0)) }
    }

    func pass(to time: TimeInterval) async {
        await settle()
        while let next = waiting.map(\.until).min(), next <= time {
            now = max(now, next)
            let due = waiting.filter { $0.until <= next }
            waiting.removeAll { $0.until <= next }
            for waiter in due { waiter.resume.resume() }
            await settle()
        }
        now = max(now, time)
    }

    func end() {
        for waiter in waiting { waiter.resume.resume() }
        waiting = []
    }

    private func settle() async {
        for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(1)) }
    }
}

private final class TimedModel: BrainModel {
    let start: @MainActor @Sendable ([ChatMessage]) async -> [BrainStreamEvent]

    init(_ start: @escaping @MainActor @Sendable ([ChatMessage]) async -> [BrainStreamEvent]) { self.start = start }

    func stream(_ messages: [ChatMessage], tools: [ToolDefinition]) -> AsyncThrowingStream<BrainStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task { [start] in
                for event in await start(messages) { continuation.yield(event) }
                continuation.finish()
            }
        }
    }
}

/// The user's words at the times of a call. The model answers `thinking` seconds after a request.
@MainActor
private final class Replay {
    let time = CallTime()
    let ears = RecordingEars()
    let mouth = StagedMouth()
    let talker = FakeTalker()
    private(set) var requests: [(at: TimeInterval, text: String)] = []
    private(set) var answers = 0
    private(set) var brain: VoiceBrain!
    var thinking: TimeInterval = 1.5
    var reply = nothing

    init() async {
        let toolbox = AgentToolbox(
            io: .init(exec: { _ in "" }, focus: { _ in true }, current: { nil }, sleep: { _ in }))
        let model = TimedModel { [weak self] messages in
            guard let self else { return [] }
            requests.append((time.now, messages.last?.content ?? ""))
            let id = requests.count
            await time.sleep(thinking)
            if id == requests.count, brain.phase == .thinking { answers += 1 }
            return reply
        }
        brain = VoiceBrain(
            hostID: "h", hostName: "devbox", ears: ears, mouth: mouth, model: model, toolbox: toolbox,
            pollInterval: .seconds(600), tickInterval: .milliseconds(5), clock: { [time] in time.now },
            sleep: { [time] in await time.sleep($0) })
        brain.live = talker
        await brain.start()
    }

    isolated deinit {
        brain.end()
        time.end()
    }

    func say(_ text: String, partial: TimeInterval, phrase: TimeInterval) async {
        await time.pass(to: partial)
        ears.partial(String(text.prefix(4)))
        await time.pass(to: phrase)
        ears.phrase(text, start: partial - 0.5, end: phrase - 0.1)
    }
}

@MainActor
@Test func aThoughtWithPausesReachesTheModelOnceWithEveryPart() async {
    let replay = await Replay()
    await replay.say("the header is broken, so", partial: 1, phrase: 3.4)
    await replay.say("and it started when we changed the.", partial: 4.4, phrase: 6.8)
    await replay.say("color of the button.", partial: 7.87, phrase: 9.3)
    await replay.say("tell api to look at it.", partial: 9.31, phrase: 13)
    #expect(replay.requests.isEmpty)
    await replay.time.pass(to: 13.1)
    #expect(
        replay.requests.map(\.text) == [
            "the header is broken, so and it started when we changed the. color of the button. tell api to look at it."
        ])
}

@MainActor
@Test func aFinishedOrderGoesToTheModelAtOnceAndAnOpenOneAfterAShortWait() async {
    for (text, wait) in [("run the tests.", 0.06), ("close it then.", 0.06), ("tell api to.", 1.21)] {
        let replay = await Replay()
        await replay.say(text, partial: 1, phrase: 2)
        await replay.time.pass(to: 2 + wait)
        #expect(replay.requests.map(\.text) == [text])
        #expect((replay.requests.first?.at ?? 0) >= 2 + wait - 0.02)
    }
}

@MainActor
@Test func aLongContinuationJoinsWhatTheModelLeftOpen() async {
    let replay = await Replay()
    await replay.say("tell api to", partial: 1, phrase: 2)
    await replay.time.pass(to: 6)
    #expect(replay.answers == 1)
    await replay.say("look at the header and at the button below it", partial: 7, phrase: 11)
    await replay.time.pass(to: 11.1)
    #expect(replay.requests.last?.text == "tell api to look at the header and at the button below it")
}

@MainActor
@Test func aQuestionTheUserContinuesAfterTheHandoverStaysOneTurn() async {
    let replay = await Replay()
    await replay.say("what did api say", partial: 1, phrase: 2)
    await replay.time.pass(to: 4)
    replay.talker.onDelegation?()
    for (requests, time) in [(2, 4.1), (3, 5.7)] {
        await replay.time.pass(to: time)
        #expect(replay.requests.count == requests)
        #expect(replay.requests.last?.text == VoiceBrain.handedOverNote)
    }
    await replay.say("about the header", partial: 6, phrase: 7)
    await replay.time.pass(to: 7.1)
    #expect(replay.requests.last?.text == "what did api say about the header")
}

@MainActor
@Test func theLiveVoiceMayStillAnswerWhileTheModelIsAskedAgain() async {
    for (late, answer) in [(true, ""), (false, "Two are open.")] {
        let replay = await Replay()
        await replay.say("which ones are open?", partial: 1, phrase: 2)
        await replay.time.pass(to: 4.4)
        #expect(replay.requests.count == 1)
        for time in [4.9, 4.95] { await replay.time.pass(to: time) }
        #expect(replay.requests.last?.text == VoiceBrain.unansweredNote)
        replay.reply = [.text("Two are open."), .finished("stop")]
        if late { replay.mouth.onEvent?(.saying("Two.")) }
        await replay.time.pass(to: 7)
        #expect(replay.mouth.streamed == answer)
        #expect(replay.requests.count == 2)
    }
}

@Test func anOpenThoughtEndsInAWordThatNeedsAnother() {
    for open in ["It is done, so.", "close the.", "compact it and then.", "I know that...", "tell api to", "And, uh,"] {
        #expect(OpenThought.isOpen(open), "\(open)")
    }
    for closed in ["Run the tests.", "Close it then.", "Yes.", "What is it waiting for?", "No, don't.", "Go back"] {
        #expect(!OpenThought.isOpen(closed), "\(closed)")
    }
}

#if os(macOS)
    /// PS_VOICE_LOG points to a mirrored conversation on the Mac.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PS_VOICE_LOG"] != nil))
    func replayOfALoggedCall() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["PS_VOICE_LOG"])
        let rows = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        func at(_ row: [String: Any]) -> TimeInterval { row["t"] as? TimeInterval ?? 0 }
        let phrases = rows.filter { $0["type"] as? String == "user_phrase" }
        let cuts = rows.filter { $0["type"] as? String == "barge_in" && $0["partial"] != nil }.map(at)
        let replay = await Replay()
        let live = rows.filter { $0["type"] as? String == "spoken" && $0["kind"] as? String == "live" }
        /// The live voice talks at the times of the call.
        func listen(until end: TimeInterval) async {
            for row in live where at(row) > replay.time.now && at(row) < end {
                await replay.time.pass(to: at(row))
                replay.mouth.onEvent?(.saying(row["text"] as? String ?? ""))
            }
            await replay.time.pass(to: end)
            await replay.time.pass(to: end)
        }
        var before = 0.0
        var delays: [TimeInterval] = []
        for (index, row) in phrases.enumerated() {
            let phrase = at(row)
            let text = row["text"] as? String ?? ""
            let partial = cuts.first { $0 > before && $0 <= phrase } ?? max(before, phrase - 0.5)
            await listen(until: partial)
            let next = index + 1 < phrases.count ? at(phrases[index + 1]) : .infinity
            let answer = rows.first { $0["type"] as? String == "reply" && at($0) >= phrase && at($0) < next }
            let isSilent =
                (answer?["generated"] as? String ?? "").isEmpty && (answer?["tool_calls"] as? [String] ?? []).isEmpty
            replay.reply = isSilent ? nothing : [.text("Yes."), .finished("stop")]
            await replay.say(text, partial: partial, phrase: phrase)
            before = phrase
            if !OpenThought.isOpen(text) { delays.append(phrase) }
        }
        await listen(until: before + 5)
        let again = replay.requests.filter { $0.text == VoiceBrain.unansweredNote }.map(\.at)
        print("REPLAY asked again at \(again)")
        let waits = delays.compactMap { said in replay.requests.first { $0.at >= said }.map { $0.at - said } }
        print(
            "REPLAY phrases \(phrases.count), requests \(replay.requests.count), not cut \(replay.answers), "
                + "median wait of a closed phrase \(waits.sorted()[waits.count / 2])")
    }
#endif
