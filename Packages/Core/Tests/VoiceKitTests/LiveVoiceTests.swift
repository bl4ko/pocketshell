@preconcurrency import AVFoundation
import Foundation
import Testing

@testable import VoiceKit

@MainActor
private final class LiveRig {
    let factory = SocketFactory()
    let line = FakeLine()
    var time: TimeInterval = 1000
    var failures: [(error: SonioxError, unspoken: [Utterance])] = []
    private(set) var voice: LiveVoice!
    private(set) var log: MouthLog!

    init() {
        let line = line
        voice = LiveVoice(
            apiKey: "sk-test", connect: factory.connect, tickInterval: .milliseconds(5),
            clock: { [weak self] in self?.time ?? 0 }, line: { line })
        log = MouthLog(voice)
        voice.onFailure = { [weak self] error, unspoken, _ in self?.failures.append((error, unspoken)) }
    }

    isolated deinit { voice.shutdown() }

    var socket: FakeSocket { factory.last! }

    func sent(_ type: String) -> [[String: Any]] { socket.sentJSON.filter { $0["type"] as? String == type } }
    var read: [String] { sent("session.instructions.append").compactMap { $0["content"] as? String } }

    func start() async {
        voice.start()
        socket.push(#"{"type":"session.started","session":{"id":"s"}}"#)
        #expect(await eventually { self.voice.isLive })
    }

    /// The transcript of `text` and, unless told otherwise, sound that is long enough for it.
    func say(_ text: String, seconds: TimeInterval? = nil) async {
        let before = log.events.count
        let audio = line.scheduled.count
        push(["type": "session.output_transcript.delta", "delta": text])
        sound(seconds ?? GPTLive.shortestSpeech(text) * 2)
        _ = await eventually(.seconds(1)) { self.log.events.count > before && self.line.scheduled.count > audio }
    }

    func sound(_ seconds: TimeInterval) {
        let data = pcm(samples: Int(seconds * GPTLive.rate), value: 6000)
        push(["type": "session.output_audio.delta", "delta": data.base64EncodedString()])
    }

    func push(_ object: [String: Any]) {
        socket.push(String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
    }

    func quiet(_ seconds: TimeInterval) {
        for _ in 0..<Int((seconds * 10).rounded()) {
            push(["type": "session.output_audio.delta", "delta": pcm(samples: 2400, value: 0).base64EncodedString()])
        }
    }

    func playOut() async {
        quiet(0.6)
        _ = await eventually { self.voice.silence >= 0.59 }
        line.playAll()
        try? await Task.sleep(for: .milliseconds(20))
        time += LiveVoice.segmentGap + 0.1
    }
}

@MainActor
@Test func liveSessionStoresNothingAndLeavesTheWorkToTheApp() async throws {
    let rig = LiveRig()
    rig.voice.history = { [.init(isUser: true, text: "Hi, key-1"), .init(isUser: false, text: "Hello.")] }
    rig.voice.scrub = { $0.replacingOccurrences(of: "key-1", with: "[redacted]") }
    rig.voice.share("Agents now: api.")
    await rig.start()
    #expect(rig.socket.url == GPTLive.url)
    #expect(rig.socket.key == "sk-test")
    let session = try #require(rig.sent("session.start").first?["session"] as? [String: Any])
    #expect(session["store"] as? Bool == false)
    #expect((session["delegation"] as? [String: Any])?["type"] as? String == "client")
    let input = try #require(session["input"] as? [[String: Any]])
    #expect(input.map { $0["role"] as? String } == ["user", "assistant", "developer"])
    #expect(!String(describing: input).contains("key-1"))
    rig.voice.share("Agents now: api.")
    rig.voice.share("Agents now: web.")
    #expect(
        await eventually {
            rig.sent("session.thinking.append").map { $0["content"] as? String } == ["Agents now: web."]
        })
}

@MainActor
@Test func liveVoiceReportsATextAsHeardOnlyAfterItWasSpokenAndPlayed() async {
    let rig = LiveRig()
    rig.voice.start()
    rig.voice.speak("Closing the website session.")
    #expect(rig.voice.isSpeaking)
    rig.socket.push(#"{"type":"session.started"}"#)
    #expect(await eventually { rig.read == [GPTLive.read("Closing the website session.")] })
    await rig.say("Closing the website session.")
    rig.time += 5
    try? await Task.sleep(for: .milliseconds(40))
    #expect(!rig.log.events.contains { if case .heard = $0 { true } else { false } }, "the audio still plays")
    await rig.playOut()
    #expect(await eventually { !rig.voice.isSpeaking })
    #expect(rig.log.events.suffix(2) == [.heard("Closing the website session. ", reply: nil), .idle])
}

@MainActor
@Test func otherWordsThanTheAnnouncementAreNeverReportedAsHeard() async {
    let text = "Closing the api tmux window in work."
    for (said, isWhole) in [
        ("Closing the api", false), ("Closing the api tmux window in work is not possible.", true),
        ("Do you want me to keep the api tmux window in work?", true),
        ("I am not closing the api tmux window in work.", true), ("Closing the app tmux window in work.", true),
    ] {
        let rig = LiveRig()
        await rig.start()
        rig.voice.speak(text)
        await rig.say(said)
        await rig.playOut()
        rig.time += LiveVoice.settleTimeout
        if isWhole {
            #expect(await eventually { !rig.voice.isSpeaking }, "the brain decides whether to say it again")
            rig.voice.speak(text)
        }
        #expect(await eventually { rig.read.count == 2 }, "a text that stopped part way is read again: \(said)")
        #expect(rig.failures.isEmpty)
        await rig.say(said)
        await rig.playOut()
        rig.time += LiveVoice.settleTimeout
        #expect(await eventually { rig.failures.count == 1 }, "the other voice says it the second time")
        #expect(!rig.log.events.contains { if case .heard = $0 { true } else { false } }, "\(said)")
    }
}

@MainActor
@Test func aQuickAnswerDoesNotTakeAwayThatTheTextWasHeard() async {
    for isPlayed in [true, false] {
        let rig = LiveRig()
        await rig.start()
        rig.voice.speak("Should I close Claude in api?")
        #expect(await eventually { rig.read.count == 1 })
        await rig.say("Should I close Claude in api?")
        if isPlayed {
            rig.quiet(0.1)
            #expect(await eventually { rig.voice.silence > 0 })
            rig.line.playAll()
            try? await Task.sleep(for: .milliseconds(30))
        }
        rig.voice.stop()
        #expect(rig.log.heard(nil) == (isPlayed ? "Should I close Claude in api? " : ""))
    }
}

@MainActor
@Test func aReplyThatStopsPartWayIsReportedAsFarAsItWasSpoken() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.stream("Closing the website session in the second tab.", reply: 3)
    rig.voice.finish()
    await rig.say("Closing the website")
    await rig.playOut()
    rig.time += LiveVoice.settleTimeout
    #expect(await eventually { !rig.voice.isSpeaking })
    #expect(rig.log.heard(3).trimmingCharacters(in: .whitespaces) == "Closing the website")
}

@MainActor
@Test func aTranscriptWithoutItsSoundIsNotHeard() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.speak("Closing the website session.")
    await rig.say("Closing the website session.", seconds: 0.1)
    await rig.playOut()
    try? await Task.sleep(for: .milliseconds(40))
    #expect(!rig.log.events.contains { if case .heard = $0 { true } else { false } }, "the sound stalled")
    rig.sound(2)
    try? await Task.sleep(for: .milliseconds(40))
    await rig.playOut()
    #expect(await eventually { rig.log.heard(nil) == "Closing the website session. " })
}

@MainActor
@Test func whenTheAppAnswersTheVoicesOwnWordsStopAndOnlyTheTextIsHeard() async {
    let rig = LiveRig()
    await rig.start()
    await rig.say("Which one")
    rig.voice.isYielding = true
    #expect(rig.log.events.suffix(2) == [.said("Which one…"), .idle])
    #expect(await eventually { rig.read == [LiveVoice.stopTalking] })
    rig.voice.stream("The header is fixed.", reply: 2)
    rig.voice.finish()
    let played = rig.line.scheduled.count
    rig.push(["type": "session.output_transcript.delta", "delta": " do you mean?"])
    rig.sound(0.5)
    #expect(await eventually { rig.voice.silence == 0 })
    try? await Task.sleep(for: .milliseconds(40))
    #expect(rig.read.count == 1, "the text waits until the voice stopped")
    rig.quiet(0.7)
    #expect(await eventually { rig.read.last == GPTLive.read("The header is fixed.") })
    #expect(rig.line.scheduled.count == played)
    await rig.say("The header is fixed.")
    await rig.playOut()
    #expect(await eventually { rig.log.heard(2) == "The header is fixed. " })
    #expect(await eventually { !rig.voice.isSpeaking })
    let events = rig.log.events.count
    rig.push(["type": "session.output_transcript.delta", "delta": "Anything else?"])
    rig.sound(0.5)
    #expect(await eventually { rig.voice.silence == 0 })
    #expect(rig.log.events.count == events, "a sentence after the answer is not heard either")
    rig.quiet(0.7)
    #expect(await eventually { rig.voice.silence > 0.65 })
    rig.voice.isYielding = false
    await rig.say("You are welcome.")
    await rig.playOut()
    #expect(await eventually { rig.log.events.contains(.said("You are welcome.")) })
}

@MainActor
@Test func ownWordsThatOnlyEndLikeTheAnnouncementAreNotHeardAsIt() async {
    let text = "Closing Claude in api."
    for (pause, isSpoken) in [(0.0, false), (0.5, true), (1.6, false), (1.6, true)] {
        let rig = LiveRig()
        await rig.start()
        rig.voice.isYielding = true
        if isSpoken {
            rig.sound(0.4)
            #expect(await eventually { rig.voice.silence == 0 })
            rig.quiet(pause)
            #expect(await eventually { rig.voice.silence > pause - 0.05 })
        }
        rig.push(["type": "session.output_transcript.delta", "delta": " I am not"])
        #expect(await eventually { rig.read == [LiveVoice.stopTalking] })
        rig.voice.speak(text)
        rig.quiet(isSpoken ? 0.1 : pause)
        try? await Task.sleep(for: .milliseconds(60))
        rig.sound(0.4)
        rig.push(["type": "session.output_transcript.delta", "delta": " closing Claude in api."])
        rig.sound(2)
        #expect(await eventually { rig.voice.silence == 0 })
        try? await Task.sleep(for: .milliseconds(60))
        await rig.playOut()
        rig.time += LiveVoice.settleTimeout
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!rig.log.events.contains { if case .heard = $0 { true } else { false } }, "\(pause) \(isSpoken)")
    }
}

@MainActor
@Test func anOwnWordWhoseSoundIsStillToComeIsNotLostWhenTheTextGoesOut() async {
    for isCut in [true, false] {
        let rig = LiveRig()
        await rig.start()
        await rig.say("Right.")
        rig.quiet(1)
        #expect(await eventually { rig.voice.silence > 0.95 })
        rig.push(["type": "session.output_transcript.delta", "delta": " Not"])
        #expect(await eventually { rig.log.events.last == .saying(" Not") })
        rig.line.playAll()
        try? await Task.sleep(for: .milliseconds(20))
        rig.voice.isYielding = isCut
        rig.voice.speak("Closing Claude in api.")
        rig.time += LiveVoice.segmentGap + 0.1
        rig.quiet(0.6)
        #expect(await eventually { rig.read.last == GPTLive.read("Closing Claude in api.") })
        rig.sound(0.2)
        rig.push(["type": "session.output_transcript.delta", "delta": " closing Claude in api."])
        rig.sound(2)
        #expect(await eventually { rig.voice.silence == 0 })
        try? await Task.sleep(for: .milliseconds(60))
        await rig.playOut()
        rig.time += LiveVoice.settleTimeout
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!rig.log.events.contains { if case .heard = $0 { true } else { false } }, "\(isCut)")
    }
}

@MainActor
@Test func aTextWaitsUntilTheVoiceEndedItsOwnWords() async {
    let rig = LiveRig()
    await rig.start()
    await rig.say("Three agents.")
    rig.voice.speak("Closing the website session.")
    try? await Task.sleep(for: .milliseconds(40))
    #expect(rig.read.isEmpty)
    await rig.playOut()
    #expect(await eventually { rig.read.count == 1 })
}

@MainActor
@Test func theSpokenPartIsReportedOnceBeforeACut() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.stream("The tests pass and the header is done.", reply: 2)
    rig.voice.finish()
    #expect(await eventually { rig.read.count == 1 })
    rig.sound(0.3)
    #expect(await eventually { rig.line.scheduled.count == 1 })
    rig.voice.reportSpoken()
    #expect(rig.log.heard(2) == "The tests", "the sound is ahead of its transcript")
    rig.voice.stop()
    #expect(rig.log.heard(2) == "The tests")
}

@MainActor
@Test func liveVoiceReadsOneTextAfterTheOther() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.stream("Sent.", reply: 4)
    rig.voice.finish()
    rig.voice.speak("Codex finished.")
    #expect(await eventually { rig.read.count == 1 })
    await rig.say("Sent.")
    await rig.playOut()
    #expect(await eventually { rig.read.last == GPTLive.read("Codex finished.") })
    #expect(rig.log.heard(4) == "Sent. ")
    #expect(!rig.log.events.contains(.idle), "the second text is still to come")
}

@MainActor
@Test func liveVoicesOwnWordsAreReportedApartFromTheTextsOfTheApp() async {
    let rig = LiveRig()
    await rig.start()
    await rig.say("Three agents.")
    #expect(
        rig.log.events == [.started, .saying("Three agents.")] || rig.log.events.contains(.saying("Three agents.")))
    await rig.playOut()
    #expect(await eventually { rig.log.events.suffix(2) == [.said("Three agents."), .idle] })
}

@MainActor
@Test func anInterruptionDropsTheRestOfTheSpeechUntilTheVoiceStartsAgain() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.stream("The tests pass and the header is done.", reply: 2)
    rig.voice.finish()
    await rig.say("The tests pass")
    rig.voice.stop()
    #expect(!rig.voice.isSpeaking)
    #expect(rig.log.heard(2) == "The tests pass")
    #expect(rig.line.stopCount > 0)
    let before = rig.line.scheduled.count
    rig.time += 3
    rig.sound(0.1)
    rig.quiet(0.4)
    #expect(await eventually { rig.voice.silence > 0.39 })
    rig.push(["type": "session.output_transcript.delta", "delta": " and the header"])
    rig.sound(0.5)
    #expect(await eventually { rig.voice.silence == 0 })
    #expect(rig.line.scheduled.count == before, "neither a late piece nor a pause of the text ends the cut")
    rig.quiet(LiveVoice.cutGap)
    await rig.say("Yes?")
    #expect(rig.line.scheduled.count > before)
}

@MainActor
@Test func aTextTheUserInterruptedBeforeItsFirstWordIsNotReadLater() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.speak("Closing the website session.")
    #expect(await eventually { rig.read.count == 1 })
    rig.voice.stop()
    #expect(await eventually { rig.read.count == 2 })
    rig.push(["type": "session.output_transcript.delta", "delta": "Closing the"])
    try? await Task.sleep(for: .milliseconds(40))
    #expect(!rig.log.events.contains { if case .saying = $0 { true } else { false } })
    let before = rig.line.scheduled.count
    rig.sound(0.1)
    try? await Task.sleep(for: .milliseconds(40))
    #expect(rig.line.scheduled.count == before || rig.line.stopCount > 1)
}

@MainActor
@Test func aLostConnectionHandsTheUnspokenTextsOverAndConnectsAgainLater() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.speak("Codex finished.")
    rig.voice.speak("Claude waits.")
    rig.socket.drop()
    #expect(await eventually { rig.failures.count == 1 })
    #expect(rig.failures.first?.unspoken.map(\.text) == ["Codex finished.", "Claude waits."])
    #expect(rig.failures.first?.error.notice == "OpenAI is not reachable")
    #expect(!rig.voice.isLive)
    #expect(!rig.voice.isSpeaking)
    rig.time += LiveVoice.retryAfter + 1
    #expect(await eventually { rig.factory.sockets.count == 2 })
}

@MainActor
@Test func aTextTheVoiceNeverSaysGoesToTheOtherVoice() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.speak("Codex finished.")
    #expect(await eventually { rig.read.count == 1 })
    rig.time += LiveVoice.sayTimeout + 1
    #expect(await eventually { rig.failures.count == 1 })
    #expect(rig.failures.first?.unspoken.map(\.text) == ["Codex finished."])
}

@MainActor
@Test func aMutedMicrophoneSendsSilenceSoTheSessionKeepsRunning() async throws {
    let rig = LiveRig()
    await rig.start()
    let sink = rig.voice.sink
    rig.voice.setMuted(true)
    sink(sine(seconds: 0.1))
    #expect(await eventually { rig.sent("session.input_audio.append").count == 1 })
    rig.voice.setMuted(false)
    sink(sine(seconds: 0.1))
    #expect(await eventually { rig.sent("session.input_audio.append").count == 2 })
    let audio = rig.sent("session.input_audio.append").compactMap {
        ($0["audio"] as? String).flatMap { Data(base64Encoded: $0) }
    }
    #expect(audio[0].count > 4000)
    #expect(audio[0].allSatisfy { $0 == 0 })
    #expect(audio[1].contains { $0 != 0 })
}

@MainActor
@Test func whatTheUserSaysWhileTheSessionOpensIsSentFirst() async throws {
    let rig = LiveRig()
    let sink = rig.voice.sink
    func sent() -> [Data] {
        rig.sent("session.input_audio.append").compactMap {
            ($0["audio"] as? String).flatMap { Data(base64Encoded: $0) }
        }
    }
    sink(sine(seconds: 0.4))
    rig.voice.start()
    for _ in 0..<15 { sink(sine(seconds: 0.1)) }
    #expect(await eventually { !rig.sent("session.start").isEmpty })
    #expect(sent().isEmpty)
    rig.socket.push(#"{"type":"session.started"}"#)
    #expect(await eventually { sent().count == 2 })
    let early = sent().reduce(0) { $0 + $1.count }
    #expect(abs(Double(early) / 48000 - 1.5) < 0.05)
    sink(sine(seconds: 0.1))
    #expect(await eventually { sent().count == 3 })
    rig.socket.drop()
    #expect(await eventually { !rig.voice.isLive })
    rig.time += LiveVoice.retryAfter + 1
    #expect(await eventually { rig.factory.sockets.count == 2 })
    sink(sine(seconds: 0.3))
    rig.socket.push(#"{"type":"session.started"}"#)
    #expect(await eventually { rig.voice.isLive })
    try await Task.sleep(for: .milliseconds(30))
    #expect(sent().isEmpty, "the brain answered what was said without the live voice")
}

@MainActor
@Test func aQuietSessionIsClosedAndOpensAgainWhenTheUserSpeaks() async {
    let rig = LiveRig()
    await rig.start()
    let first = rig.socket
    rig.time += LiveVoice.restAfter + 1
    #expect(await eventually { !rig.voice.isLive })
    #expect(await eventually { first.sentJSON.last?["type"] as? String == "session.close" })
    #expect(rig.failures.isEmpty)
    #expect(rig.factory.sockets.count == 1)
    rig.voice.wake()
    #expect(rig.factory.sockets.count == 2)
}

@MainActor
@Test func aDelegationIsAnsweredSilentlyAndReported() async {
    let rig = LiveRig()
    var delegations = 0
    rig.voice.onDelegation = { delegations += 1 }
    await rig.start()
    rig.push(["type": "session.delegation.created", "delegation": ["id": "item_1", "target": "client"]])
    #expect(await eventually { delegations == 1 })
    #expect(
        await eventually { rig.sent("session.thinking.append").first?["delegation_id"] as? String == "item_1" })
}

@MainActor
@Test func aRedactedAnnouncementIsReportedInTheWordsOfTheApp() async {
    let rig = LiveRig()
    rig.voice.scrub = { $0.replacingOccurrences(of: "key-1", with: "[redacted]") }
    await rig.start()
    rig.voice.speak("Telling Claude: use key-1.")
    #expect(await eventually { rig.read == [GPTLive.read("Telling Claude: use [redacted].")] })
    await rig.say("Telling Claude, use redacted.")
    await rig.playOut()
    #expect(await eventually { rig.log.heard(nil) == "Telling Claude: use key-1. " })
}

@MainActor
@Test func theIdleLagIsKnownOnlyWhileTheVoiceReportsItsOwnIdle() async {
    let rig = LiveRig()
    await rig.start()
    var lags: [TimeInterval] = []
    let log = rig.voice.onEvent
    rig.voice.onEvent = { [weak rig] event in
        if event == .idle { lags.append(rig?.voice.lag ?? -1) }
        log?(event)
    }
    rig.voice.speak("Closing the website session.")
    #expect(await eventually { rig.read.count == 1 })
    await rig.say("Closing the website session.")
    await rig.playOut()
    #expect(await eventually { !rig.voice.isSpeaking })
    #expect(lags.count == 1 && lags[0] >= LiveVoice.segmentGap)
    #expect(rig.voice.lag == 0)
    rig.voice.speak("Closing the website session.")
    rig.voice.stop()
    #expect(lags.last == 0)
}

@Test func anAnnouncementIsOnlyTheSameWords() {
    #expect(GPTLive.isSame("closing Codex in webtools", as: "Closing Codex in web|tools."))
    #expect(GPTLive.isSame("Closing tab two.", as: "Closing tab 2."))
    #expect(GPTLive.isSame("Asking for version one point two.", as: "Asking for version 1.2."))
    #expect(!GPTLive.isSame("I am not closing Claude in api.", as: "Closing Claude in api."))
    #expect(!GPTLive.isSame("Closing tab five.", as: "Closing tab 9."))
    #expect(!GPTLive.isSame("", as: "Closing tab 9."))
}

@Test func coverageCountsWordsInOrderAndNeedsTheEnd() {
    func check(_ text: String, _ said: String) -> Bool {
        let result = GPTLive.coverage(of: text, in: said)
        return result.share >= 0.85 && result.reachedEnd
    }
    #expect(check("Closing the website session.", "closing the Website session"))
    #expect(check("Closing Codex in web|tools.", "Closing Codex in webtools."))
    #expect(check("Closing Codex in web|tools.", "Closing Codex in web tools."))
    #expect(!check("Closing the website session.", "Three agents."))
    #expect(!check("Close api not web", "web not api close"))
    #expect(check("Closing tab 2.", "Closing tab two."))
    #expect(check("All 212 tests pass.", "All two hundred and twelve tests pass."))
    #expect(!check("Closing tab 2.", "Closing tab three."))
    #expect(!check("Sent.", ""))
    #expect(
        !check(
            "Telling Claude in api to run the tests and then push to main",
            "Telling Claude in api to run the tests and then push to"))
}

@MainActor
@Test func factsThatArriveWhileTheSessionOpensAreNotLost() async {
    let rig = LiveRig()
    rig.voice.start()
    rig.voice.share("Agents now: api.")
    rig.socket.push(#"{"type":"session.started"}"#)
    #expect(
        await eventually {
            rig.sent("session.thinking.append").map { $0["content"] as? String } == ["Agents now: api."]
        })
}

@Test func longTextsAreSplitBelowTheAppendLimitWithoutLosingWords() {
    let text = Array(repeating: "The quick agent fixed a bug.", count: 120).joined(separator: " ")
    let chunks = GPTLive.chunks(text)
    #expect(chunks.count > 2)
    #expect(chunks.allSatisfy { $0.count <= 900 })
    #expect(chunks.joined(separator: " ") == text)
    #expect(chunks.dropLast().allSatisfy { $0.hasSuffix(".") })
    #expect(GPTLive.chunks("Sent.") == ["Sent."])
}

@Test func aFlushedPhraseKeepsTheWordsOfItsPreview() {
    func repaired(_ previews: [String], _ phrase: String) -> EarsEvent {
        var repair = PhraseRepair(watch: QuietWatch(after: 0.5))
        for preview in previews { _ = repair.partial(preview) }
        return repair.phrase(phrase)
    }
    #expect(repaired(["Close billing."], "...") == .phrase("Close billing."))
    #expect(repaired(["Close the website session"], ".. Close the website.") == .phrase("Close the website session"))
    #expect(repaired(["Tell api"], ",... Tell api to run.") == .phrase("Tell api to run."))
    #expect(repaired([], "...") == .partial(""))
    var off = PhraseRepair(watch: nil)
    _ = off.partial("Close billing.")
    #expect(off.phrase("...") == .phrase("..."), "ears that never flush pass every phrase on")
    #expect(repaired(["Close billing.", ""], "No.") == .phrase("No."), "an ended preview must not come back")
    var repair = PhraseRepair(watch: QuietWatch(after: 0.5))
    _ = repair.partial("Close billing now.")
    _ = repair.phrase("Close billing now.")
    #expect(repair.phrase("No.") == .phrase("No."))
}

@Test func quietWatchFiresOncePerUtteranceAlsoInANoisyRoom() {
    for noise in [Float(0.0005), 0.008] {
        let watch = QuietWatch(after: 0.5)
        func run(_ level: Float, _ seconds: Double) -> Int {
            (0..<Int(seconds / 0.02)).filter { _ in watch.append(level: level, seconds: 0.02, at: 0) }.count
        }
        _ = run(noise, 40)
        #expect(run(noise, 5) == 0, "the room itself is not speech")
        #expect(run(0.08, 1) == 0)
        #expect(run(noise, 0.3) == 0, "a short pause is not the end")
        #expect(run(0.08, 0.5) == 0)
        #expect(run(noise, 5) == 1)
        #expect(run(0.08, 0.04) + run(noise, 2) == 0, "a click is not speech")
    }
}

@available(iOS 26, macOS 26, *)
@Test func aPhraseStartsWithItsFirstWordAndNotWithTheQuietBeforeIt() {
    let watch = QuietWatch(after: 0.5)
    var now: TimeInterval = 100
    func run(_ level: Float, _ seconds: Double) {
        for _ in 0..<Int((seconds / 0.02).rounded()) {
            now += 0.02
            _ = watch.append(level: level, seconds: 0.02, at: now)
        }
    }
    run(0.0005, 1)
    run(0.08, 1)
    run(0.0005, 1)
    run(0.08, 0.04)
    run(0.0005, 1)
    let yes = now
    run(0.08, 0.4)
    run(0.0005, 1)
    var repair = PhraseRepair(watch: watch)
    func start(_ from: TimeInterval, _ to: TimeInterval) -> TimeInterval {
        guard case .spoken(let start, _) = repair.event(.spoken(start: from, end: to)) else { return -1 }
        return start
    }
    #expect(abs(start(yes - 1.2, yes + 0.6) - yes) < 0.03, "the click before it is not speech")
    #expect(start(yes + 0.1, yes + 0.6) == yes + 0.1, "a start after the sound began stays")
    #expect(abs(start(100, 102.5) - 101) < 0.03)
    var off = PhraseRepair(watch: nil)
    #expect(off.event(.spoken(start: 100, end: 102.5)) == .spoken(start: 100, end: 102.5))
}

@MainActor
@Test func aNewTextRightAfterTheCutTextIsHeardFromItsFirstWord() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.stream("The homepage image build worked and the changes are merged.", reply: 2)
    rig.voice.finish()
    await rig.say("The homepage")
    rig.voice.stop()
    #expect(await eventually { rig.read.last == LiveVoice.stopReading }, "GPT-Live goes back to the text otherwise")
    let before = rig.line.scheduled.count
    rig.voice.speak("Codex finished.")
    for (words, seconds) in [(" image", 0.3), (" build", 0.2)] {
        rig.push(["type": "session.output_transcript.delta", "delta": words])
        rig.sound(seconds)
    }
    try? await Task.sleep(for: .milliseconds(40))
    #expect(rig.line.scheduled.count == before)
    await rig.say(" Codex")
    await rig.say(" finished.", seconds: 1)
    await rig.playOut()
    #expect(await eventually { rig.log.heard(nil) == "Codex finished. " })
}

@MainActor
@Test func aNotAfterACutIsNeverLeftOut() async {
    let old = "The homepage image build worked and the notes are merged. I am not done."
    for deltas in [
        ["I am not closing Claude in api."], [" Not", " closing", " Claude", " in", " api."],
        [" I", " am", " not", " closing", " Claude", " in", " api."],
        [" image", " not", " closing", " Claude", " in", " api."],
        [" image build", " I am not closing Claude in api."],
    ] {
        let rig = LiveRig()
        await rig.start()
        rig.voice.stream(old, reply: 2)
        rig.voice.finish()
        await rig.say("The homepage")
        rig.voice.stop()
        rig.voice.speak("Closing Claude in api.")
        for delta in deltas { rig.push(["type": "session.output_transcript.delta", "delta": delta]) }
        rig.sound(2)
        await rig.playOut()
        rig.voice.reportSpoken()
        rig.time += LiveVoice.settleTimeout + 0.5
        let said = await eventually {
            rig.log.events.contains { event in
                guard case .said(let words) = event else { return false }
                return words.lowercased().contains("not closing")
            }
        }
        #expect(said, "\(deltas)")
        #expect(rig.log.heard(nil).isEmpty, "\(deltas)")
    }
}

@MainActor
@Test func aTextWaitsWhileTheCutTextStillArrives() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.stream("The homepage image build worked and the changes are merged.", reply: 2)
    rig.voice.finish()
    await rig.say("The homepage")
    rig.voice.stop()
    rig.voice.speak("Codex finished.")
    #expect(await eventually { rig.read.contains { $0.contains("Codex finished.") } })
    for _ in 0..<3 {
        rig.time += LiveVoice.sayTimeout * 0.6
        rig.sound(0.2)
        try? await Task.sleep(for: .milliseconds(30))
    }
    #expect(rig.voice.lastError == nil)
    #expect(rig.voice.isLive)
}

@MainActor
@Test func aCutTextThatIsReadAgainIsHeard() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.speak("Closing the website session.")
    #expect(await eventually { rig.read.count == 1 })
    await rig.say("Closing the")
    rig.voice.stop()
    rig.voice.speak("Closing the website session.")
    let before = rig.line.scheduled.count
    rig.push(["type": "session.output_transcript.delta", "delta": " website"])
    rig.sound(0.2)
    try? await Task.sleep(for: .milliseconds(40))
    #expect(rig.line.scheduled.count == before)
    await rig.say(" Closing the website session.")
    await rig.playOut()
    #expect(await eventually { rig.log.heard(nil) == "Closing the website session. " })
}

@MainActor
@Test func latePiecesOfSoundPlayWithoutAGap() async {
    let rig = LiveRig()
    await rig.start()
    var notices: [String] = []
    rig.voice.onNotice = { notices.append($0) }
    func piece(at time: TimeInterval) async -> TimeInterval {
        rig.time = time
        let count = rig.line.scheduled.count
        rig.sound(0.1)
        #expect(await eventually { rig.line.scheduled.count == count + 1 })
        let buffer = rig.line.scheduled[count]
        return Double(buffer.frameLength) / buffer.format.sampleRate
    }
    #expect(abs(await piece(at: 1000) - 0.1 - LiveVoice.firstCushion) < 0.001)
    for (index, late) in [0.02, 0.15, 0, 0.19, 0.08].enumerated() {
        let length = await piece(at: 1000 + Double(index + 1) * 0.1 + late)
        #expect(abs(length - 0.1) < 0.001, "late by \(late) s")
    }
    let length = await piece(at: 1001.1)
    #expect(length > 0.1 + LiveVoice.firstCushion, "after a gap the cushion is larger")
    rig.voice.stop()
    #expect(notices.count == 1 && notices[0].contains("1 gaps"))
}

@MainActor
@Test func aStalledConnectionDoesNotEndTheText() async {
    let rig = LiveRig()
    await rig.start()
    rig.voice.speak("Closing the website session.")
    #expect(await eventually { rig.read.count == 1 })
    await rig.say("Closing the website session.")
    rig.line.playAll()
    try? await Task.sleep(for: .milliseconds(20))
    rig.time += LiveVoice.segmentGap + 0.4
    try? await Task.sleep(for: .milliseconds(40))
    #expect(rig.log.heard(nil).isEmpty, "the end of its sound is still on the way")
    rig.sound(0.5)
    #expect(await eventually { rig.line.scheduled.count == 2 })
    await rig.playOut()
    #expect(await eventually { rig.log.heard(nil) == "Closing the website session. " })
}

@MainActor
@Test func theLagStartsWhenTheSoundEndedAndNotWhenItArrived() async {
    let rig = LiveRig()
    await rig.start()
    var lag: TimeInterval?
    let log = rig.voice.onEvent
    rig.voice.onEvent = { [weak rig] event in
        if case .heard = event { lag = rig?.voice.lag }
        log?(event)
    }
    rig.voice.speak("Closing the website session.")
    #expect(await eventually { rig.read.count == 1 })
    await rig.say("Closing the website session.")
    rig.time += 3
    await rig.playOut()
    #expect(await eventually { lag != nil })
    #expect(lag! < 1, "the sound came in one burst and played for three seconds")
}
