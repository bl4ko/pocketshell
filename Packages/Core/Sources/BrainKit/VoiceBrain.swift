import Combine
import Foundation
import MonitorKit
import VoiceKit

@MainActor
public final class VoiceBrain: ObservableObject {
    public enum Mode: Equatable, Sendable {
        case off
        case starting
        case conversing
        case dictation(String)
    }

    public enum Speaker: Equatable, Sendable {
        case user, brain, app
    }

    public struct Caption: Equatable, Sendable {
        public var speaker: Speaker
        public var text: String

        public init(_ speaker: Speaker, _ text: String) {
            self.speaker = speaker
            self.text = text
        }
    }

    public struct Audio {
        public var start: @MainActor () async throws -> Void
        public var stop: @MainActor () -> Void

        public init(start: @escaping @MainActor () async throws -> Void, stop: @escaping @MainActor () -> Void) {
            self.start = start
            self.stop = stop
        }

        public static var none: Audio { Audio(start: {}, stop: {}) }
    }

    @Published public private(set) var mode: Mode = .off
    @Published public private(set) var phase: TurnTaking.Phase = .listening
    @Published public private(set) var caption: Caption?
    @Published public private(set) var detail: String?
    @Published public private(set) var inputLevel: Float = 0
    @Published public private(set) var outputLevel: Float = 0
    @Published public private(set) var muted = false
    @Published public private(set) var interrupted = false
    @Published public private(set) var lastTiming: TurnTiming?
    @Published public private(set) var waitingPrompts: [WaitingPrompt] = []
    @Published public private(set) var pendingSend: PendingSend?
    @Published public private(set) var pendingConfirmation: PendingConfirmation?
    public var onDictation: ((String) -> Void)?
    public var onEnded: (() -> Void)?
    public var onUserTurn: ((UserTurn) -> Void)?
    public var onTurnTimed: ((TurnTiming) -> Void)?
    public var providers = BenchmarkProviders(ears: "", mouth: "", model: "")
    public var readsReplies = true
    public var log: ConversationLog?

    public var unsent: UnsentMessages?
    public weak var live: (any LiveTalker)? {
        didSet { live?.onDelegation = { [weak self] in self?.delegated() } }
    }

    public let toolbox: AgentToolbox
    public let hostID: String
    public let hostName: String
    public private(set) var conversation: Conversation
    private let ears: VoiceEars
    private let mouth: VoiceMouth
    private let model: BrainModel?
    private let store: ConversationStore?
    private let audio: Audio
    private let inputMute: InputMute?
    private let clock: @MainActor () -> TimeInterval
    private let now: @MainActor () -> Date
    private let pollInterval: Duration
    private let tickInterval: Duration
    private let sleep: @MainActor (TimeInterval) async -> Void
    private var machine: TurnTaking
    private var events = AgentEventQueue()
    private var detector = AgentEventDetector()
    private var turnTask: Task<Void, Never>?
    private var turnID = 0
    private var tickTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var fillerIndex = 0
    private var streamingReply: String?
    private var heard: (at: TimeInterval, start: TimeInterval?, end: TimeInterval?)?
    private var spoken: (start: TimeInterval, end: TimeInterval)?
    private var timing: TurnClock?
    private var replies: [Reply] = []
    private var replyID = 0
    private var turnActive = false
    private var turnText: String?
    private var userUtterances: [String] = []
    private var carry: String?
    private var echo = EchoGuard()
    private var partialSince: TimeInterval?
    private var asking: (heard: String, total: Int, done: TimeInterval?)?
    private var mouthQuiet: TimeInterval? = -.infinity
    private var agentSegment = false
    private var answered: [String: InteractivePrompt] = [:]
    private var notes: [String] = []
    private var driving: [String: TimeInterval] = [:]
    private var tapped: Set<String> = []
    private var replyTracker = ReplyTracker()
    private var replyOffer: AgentReply?
    private var telling: AgentReply?
    private var logNotes: [String] = []
    private var stopWindow: StopWindow?
    private var heldSpeech: HeldSpeech?
    private var phraseSince: TimeInterval?
    private var lastPhrase: (text: String, at: TimeInterval)?
    /// What the brain said last in this call, until the user's next turn.
    private var lastReply: String?
    private var menuAnswer: Task<String, Never>?
    private var saying = ""
    private var handedOver = false
    private var left: (text: String, at: TimeInterval)?
    /// The live voice's words since the user's last phrase.
    private var voiceSaid = ""
    private var tookOver = false

    private enum StopWindow: Equatable {
        case speaking(heard: String)
        case counting(until: TimeInterval)
        case cut(at: TimeInterval)
    }

    /// What the user heard of the question or announcement of the held action. The live voice talks on its own, so a
    /// "yes" counts only after the whole text, and before the voice says something newer.
    private struct HeldSpeech {
        static let overlap: TimeInterval = 0.5

        let pending: PendingConfirmation
        let began: TimeInterval
        var heard = ""
        /// From when an answer counts. The live voice reports the text after its end, the on-device voice at its start.
        var done: TimeInterval?
        var newer: TimeInterval?

        mutating func hear(_ text: String, at time: TimeInterval, lag: TimeInterval) {
            guard done == nil else { return talk(at: time) }
            heard += " " + text
            func plain(_ text: String) -> String { AgentResolver.normalize(SpeechChunker.clean(text)) }
            if plain(heard).hasSuffix(plain(pending.question)) {
                done = lag > 0 ? time - lag - Self.overlap : time
            }
        }

        mutating func talk(at time: TimeInterval) {
            if done != nil, newer == nil { newer = time }
        }

        func isAnswered(from start: TimeInterval) -> Bool {
            guard let done, start >= done else { return false }
            return newer.map { start < $0 } ?? true
        }
    }

    private struct Reply {
        let id: Int
        var heard = ""
        var appended = false
    }

    public static let pausedCaption = "Paused by another audio session"
    public static let fillers = ["Hmm.", "One moment.", "Let me think."]

    public init(
        hostID: String, hostName: String, ears: VoiceEars, mouth: VoiceMouth, model: BrainModel?,
        toolbox: AgentToolbox, store: ConversationStore? = nil, audio: Audio = .none, inputMute: InputMute? = nil,
        pollInterval: Duration = .seconds(5),
        tickInterval: Duration = .milliseconds(150),
        clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        now: @escaping @MainActor () -> Date = { Date() },
        sleep: @escaping @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.hostID = hostID
        self.hostName = hostName
        self.ears = ears
        self.mouth = mouth
        self.model = model
        self.toolbox = toolbox
        self.store = store
        self.audio = audio
        self.inputMute = inputMute
        self.pollInterval = pollInterval
        self.tickInterval = tickInterval
        self.clock = clock
        self.now = now
        self.sleep = sleep
        conversation = Conversation(hostID: hostID, now: now())
        machine = TurnTaking(now: clock())
        toolbox.onSent = { [weak self] agent, text in
            self?.detail = "Sent to \(agent.spokenName): \(text)"
            self?.delivered(agent.id, text: text, isPrompt: true)
            self?.record(.sent(agent: agent.spokenName, text: text))
            self?.unsent?.delivered(text, to: agent, hostID: hostID)
        }
    }

    public var isOn: Bool { mode != .off }

    public func start() async {
        guard mode == .off else { return }
        mode = .starting
        caption = nil
        detail = nil
        conversation = store?.load(hostID: hostID, now: now()) ?? Conversation(hostID: hostID, now: now())
        machine = TurnTaking(now: clock())
        events = AgentEventQueue()
        detector = AgentEventDetector()
        replies = []
        turnActive = false
        turnText = nil
        userUtterances = []
        carry = nil
        echo = EchoGuard()
        partialSince = nil
        mouthQuiet = -.infinity
        agentSegment = false
        interrupted = false
        waitingPrompts = []
        pendingSend = nil
        pendingConfirmation = nil
        answered = [:]
        notes = (unsent?.on(hostID) ?? []).map {
            "[app: This message to \($0.agentName) was not sent when an earlier voice call ended: «\($0.text)». A card "
                + "on the screen offers it after the call. Send it only if the user asks, with exactly this text.]"
        }
        driving = [:]
        replyTracker = ReplyTracker()
        replyOffer = nil
        telling = nil
        stopWindow = nil
        saying = ""
        handedOver = false
        live?.isYielding = false
        left = nil
        voiceSaid = ""
        lastPhrase = nil
        lastReply = nil
        ears.onEvent = { [weak self] in self?.hear($0) }
        mouth.onEvent = { [weak self] in self?.mouthChanged($0) }
        ears.muted = muted
        do {
            try await ears.start()
            guard mode == .starting else { return }
            try await audio.start()
        } catch {
            guard mode == .starting else { return }
            ears.stop()
            audio.stop()
            mode = .off
            caption = Caption(.app, error.localizedDescription)
            return
        }
        guard mode == .starting else { return }
        inputMute?.start(muted: muted) { [weak self] on in
            guard let self, isOn, on != muted else { return }
            applyMuted(on)
        }
        let tickInterval = tickInterval
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.feed(.tick)
                self?.advanceStopWindow()
                self?.answerWhatNobodyAnswered()
                try? await Task.sleep(for: tickInterval)
            }
        }
        guard model != nil else {
            fallBack(BrainError.notConfigured)
            return
        }
        mode = .conversing
        model?.warmUp()
        pollTask = Task { [weak self] in await self?.poll() }
        turnID += 1
        let id = turnID
        turnTask = Task { [weak self] in await self?.greet(id) }
    }

    public func end(reason: String = "ended") {
        guard mode != .off else { return }
        keepUnsent()
        mode = .off
        menuAnswer?.cancel()
        turnTask?.cancel()
        turnTask = nil
        live?.reportSpoken()
        sealTurn(speaking: mouth.isSpeaking)
        tickTask?.cancel()
        pollTask?.cancel()
        mouth.stop()
        endAgentSegment()
        ears.stop()
        audio.stop()
        inputMute?.stop()
        toolbox.gate = ConfirmationGate()
        closeStopWindow()
        conversation.touch(now())
        store?.save(conversation)
        caption = nil
        detail = nil
        timing = nil
        interrupted = false
        waitingPrompts = []
        pendingSend = nil
        pendingConfirmation = nil
        phase = .listening
        inputLevel = 0
        outputLevel = 0
        record(.sessionEnd(reason: reason))
        onEnded?()
    }

    private func keepUnsent() {
        for held in [toolbox.gate.pending].compactMap({ $0 }) + toolbox.gate.waiting {
            var kept = false
            if case .sendPrompt(let id, let text) = held.action, let unsent,
                let agent = toolbox.agents.first(where: { $0.id == id })
            {
                unsent.add(UnsentMessage(hostID: hostID, agent: agent, text: text))
                kept = true
            }
            record(
                .confirmation(kept ? .kept : .dropped, question: held.question, action: Self.describe(held.action)))
        }
    }

    public func notice(_ text: String) {
        detail = text
    }

    public func record(_ event: ConversationEvent) {
        log?.record(event)
    }

    public func setMuted(_ on: Bool) {
        applyMuted(on)
        if isOn { inputMute?.set(on) }
    }

    private func applyMuted(_ on: Bool) {
        muted = on
        ears.muted = on
        if case .dictation = mode {} else { live?.setMuted(on) }
        restartStopWindow()
        feed(.muted(on))
    }

    public func audioInterrupted(_ began: Bool) {
        guard isOn, began != interrupted else { return }
        interrupted = began
        record(.interruption(began: began))
        feed(.interrupted(began))
        if began {
            stopMouth()
            caption = Caption(.app, Self.pausedCaption)
        } else if caption == Caption(.app, Self.pausedCaption) {
            caption = nil
        }
    }

    public static let toolGrace: TimeInterval = 3

    public func noteAgents(_ listed: [BrainAgent]) {
        let now = clock()
        driving = driving.filter { $0.value > now }
        let agents = listed.filter { driving[$0.id] == nil && !tapped.contains($0.id) }
        answered = answered.filter { id, prompt in
            agents.contains { $0.id == id && $0.prompt?.sameContent(prompt) == true }
        }
        let current = agents.compactMap { agent -> WaitingPrompt? in
            guard agent.status == .waiting, let prompt = agent.prompt, answered[agent.id]?.sameContent(prompt) != true
            else { return nil }
            return WaitingPrompt(agentID: agent.id, agentName: agent.spokenName, prompt: prompt)
        }
        let kept = waitingPrompts.compactMap { old in current.first { $0.agentID == old.agentID } }
        let shown = kept + current.filter { new in !kept.contains { $0.agentID == new.agentID } }
        if shown != waitingPrompts { waitingPrompts = shown }
        if shown.isEmpty, machine.promptOpen { feed(.promptClosed) }
        if readsReplies {
            for check in replyTracker.update(agents, present: Set(listed.map(\.id))) { fetchReply(check) }
        }
        var hasPrompt = false
        var hasOther = false
        for event in detector.update(agents) {
            if let prompt = event.prompt, answered[event.agentID]?.sameContent(prompt) == true { continue }
            if let prompt = event.prompt, toolbox.handedOver[event.agentID]?.sameQuestion(prompt) == true { continue }
            if event.kind == .done,
                replyTracker.isTracking(event.agentID)
                    || events.replies.contains(where: { $0.agentID == event.agentID })
            {
                continue
            }
            record(
                .agentEvent(
                    agent: event.name, kind: event.kind == .waiting ? "waiting" : "done",
                    question: event.prompt?.question, options: event.prompt?.options.map(\.label) ?? []))
            events.push(event)
            if event.prompt != nil { hasPrompt = true } else { hasOther = true }
        }
        if hasPrompt { feed(.promptQueued) }
        if hasOther { feed(.eventQueued) }
        askNextHeldPrompt(listed)
        live?.share(Self.liveFacts(toolbox.agents, others: toolbox.others))
    }

    private func askNextHeldPrompt(_ listed: [BrainAgent]) {
        events.keepHeld(
            Set(listed.filter { $0.status == .waiting || driving[$0.id] != nil || tapped.contains($0.id) }.map(\.id)))
        let held = Set(events.held.map(\.agentID))
        guard waitingPrompts.allSatisfy({ held.contains($0.agentID) }), driving.isEmpty, tapped.isEmpty,
            toolbox.gate.pending == nil, events.releaseHeld()
        else { return }
        feed(.promptReleased)
    }

    public func answer(_ waiting: WaitingPrompt, option number: Int) async {
        guard isOn, tapped.insert(waiting.agentID).inserted else { return }
        if machine.promptSpeaking { stopMouth() }
        dropHeldAnswer(for: waiting.agentID)
        let result = await toolbox.answerPrompt(agentID: waiting.agentID, number: number, expected: waiting.prompt)
        tapped.remove(waiting.agentID)
        guard isOn else { return }
        let label = waiting.prompt.options.first { $0.number == number }?.label ?? "option \(number)"
        let failure = AgentToolbox.failure(result)
        record(.promptAnswered(agent: waiting.agentName, option: number, label: label, failure: failure))
        if let failure {
            detail = failure
            return
        }
        answered[waiting.agentID] = waiting.prompt
        delivered(waiting.agentID, text: label, isPrompt: false)
        events.remove(agentID: waiting.agentID)
        waitingPrompts.removeAll { $0.agentID == waiting.agentID }
        if waitingPrompts.isEmpty { feed(.promptClosed) }
        detail = "Chose \(label) for \(waiting.agentName)"
        notes.append(
            "[app: The user tapped option \(number), «\(label)», for \(waiting.agentName)'s question "
                + "«\(waiting.prompt.question)» on screen. It was sent.]")
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            if let agents = await self?.toolbox.listAgents(), !Task.isCancelled { self?.noteAgents(agents) }
            await self?.poll()
        }
    }

    private func dropHeldAnswer(for agentID: String) {
        guard let held = toolbox.gate.pending, AgentToolbox.agentID(held.action) == agentID else { return }
        switch held.action {
        case .answer, .choose, .key: break
        default: return
        }
        record(.confirmation(.dropped, question: held.question, action: Self.describe(held.action)))
        toolbox.gate.cancel()
        if stopWindow != nil { stopMouth() }
        closeStopWindow()
        refreshPendingSend()
    }

    private func endsVoiceMode(_ text: String) -> Bool {
        let before = lastPhrase.flatMap { (phraseSince ?? clock()) - $0.at < Self.joinWithin ? $0.text : nil }
        if StopCommand.isGiven(in: text) { return before.map { !StopCommand.leavesOpen($0) } ?? true }
        if let before, StopCommand.isGiven(in: before + " " + text) { return true }
        guard let reply = lastReply else { return false }
        return StopCommand.isOffered(in: reply) && StopCommand.namesOnlyVoiceMode(text)
            || StopCommand.isAsked(in: reply) && ConfirmationGate.isAffirmative(text)
    }

    private func hear(_ event: EarsEvent) {
        guard isOn else { return }
        switch event {
        case .partial, .phrase:
            if interrupted { return }
        default:
            break
        }
        switch event {
        case .partial(let text) where !text.isEmpty && !Self.hasWords(text):
            // Room noise comes as a bare "." and must not stop the voice.
            break
        case .phrase(let text) where !Self.hasWords(text):
            spoken = nil
            partialSince = nil
            feed(.userPartial(""))
        case .partial(let text):
            if text.isEmpty {
                partialSince = nil
            } else {
                if partialSince == nil { partialSince = clock() }
                if isEcho(text, since: partialSince, until: clock() - 1) { break }
                live?.wake()
                if isBackchannel(text) { break }
                live?.isYielding = false
                restartStopWindow()
                caption = Caption(.user, text)
            }
            feed(.userPartial(text))
        case .phrase(let text):
            let span = spoken
            spoken = nil
            let echoed =
                isEcho(text, since: span?.start ?? partialSince, until: span?.end ?? clock() - 2)
                && !answersPrompt(text, start: span?.start) && !(stopWindow != nil && ConfirmationGate.isRefusal(text))
            let since = span?.start ?? partialSince
            partialSince = nil
            guard !echoed, !isBackchannel(text) else {
                record(.echoDropped(text: text))
                feed(.userPartial(""))
                break
            }
            record(.userPhrase(text: text, speechStart: span?.start, speechEnd: span?.end))
            live?.isYielding = false
            heard = (clock(), span?.start, span?.end)
            phraseSince = since
            feed(.userPhrase(text))
            heard = nil
            phraseSince = nil
        case .spoken(let start, let end):
            spoken = (start, end)
        case .level(let level):
            inputLevel = level
        case .failed(let message):
            record(.earsFailed(message))
            caption = Caption(.app, message)
        }
    }

    private static func hasWords(_ text: String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

    private func answersPrompt(_ text: String, start: TimeInterval?) -> Bool {
        guard let start, let done = asking?.done, start >= done else { return false }
        let said = ExplicitChoice.words(text)
        return waitingPrompts.contains { ExplicitChoice.numbers(said, in: $0.prompt.options).count == 1 }
    }

    private func isEcho(_ text: String, since: TimeInterval?, until: TimeInterval) -> Bool {
        if ears.hearsAgentText { return false }
        if let mouthQuiet, until > mouthQuiet + 0.3 { return false }
        return echo.matches(text, since: (since ?? clock()) - 2)
    }

    private func mouthChanged(_ event: MouthEvent) {
        switch event {
        case .started:
            mouthQuiet = nil
            restartStopWindow()
            record(.mouth(speaking: true))
            feed(.mouthStarted)
        case .upcoming(let text):
            agentSegment = true
            ears.agentSaid(text, end: false)
        case .heard(let text, let reply):
            echo.heard(text, at: clock())
            if reply == nil {
                heldSpeech?.hear(text, at: clock(), lag: live?.lag ?? 0)
            } else {
                heldSpeech?.talk(at: clock())
            }
            if var ask = asking, ask.done == nil {
                ask.heard += text
                if ask.heard.components(separatedBy: PromptSpeech.closing).count > ask.total { ask.done = clock() }
                asking = ask
            }
            if reply == nil, case .speaking(let heard) = stopWindow { stopWindow = .speaking(heard: heard + text) }
            guard let index = replies.firstIndex(where: { $0.id == reply }) else { break }
            replies[index].heard += text
            caption = Caption(.brain, replies[index].heard.trimmingCharacters(in: .whitespacesAndNewlines))
            if timing?.firstAudio == nil { timing?.firstAudio = clock() }
        case .saying(let delta):
            echo.heard(delta, at: clock())
            heldSpeech?.talk(at: clock())
            saying += delta
            caption = Caption(.brain, saying.trimmingCharacters(in: .whitespacesAndNewlines))
            if timing?.firstAudio == nil { timing?.firstAudio = clock() }
            voiceSaid += delta
        case .said(let text):
            record(.spoken(.live, text: text))
            notes.append("[app: The live voice said this to the user: «\(text)»]")
        case .idle:
            saying = ""
            mouthQuiet = clock() - (live?.isLive == true ? live?.lag ?? 0 : 0)
            restartStopWindow()
            record(.mouth(speaking: false))
            outputLevel = 0
            noticeEnded()
            feed(.mouthIdle)
            if !events.replies.isEmpty { feed(.eventQueued) }
            if !turnActive { settleTurn() }
            completeTiming()
        case .level(let level): outputLevel = level
        }
    }

    // `mouth.stop()` reports `.idle` before it returns, and the mouth may have reported the whole sentence as heard
    // when its first buffer started: a window still `.speaking` would open for an announcement nobody heard.
    private func stopMouth() {
        if stopWindow != nil { stopWindow = .cut(at: clock()) }
        mouth.stop()
    }

    private func settleTurn() {
        logHeard(cut: false)
        telling = nil
        replies = []
        turnText = nil
        endAgentSegment()
    }

    private func endAgentSegment() {
        guard agentSegment else { return }
        agentSegment = false
        ears.agentSaid("", end: true)
    }

    private func feed(_ input: TurnTaking.Input) {
        guard isOn else { return }
        switch input {
        case .userPartial(let text) where !text.isEmpty: menuAnswer?.cancel()
        case .userPhrase, .interrupted(true): menuAnswer?.cancel()
        default: break
        }
        let effects = machine.handle(input, at: clock())
        if phase != machine.phase { phase = machine.phase }
        logCut(input, effects)
        if effects.contains(.cancelBrain) {
            turnTask?.cancel()
            turnTask = nil
            timing = nil
            live?.reportSpoken()
            sealTurn(speaking: mouth.isSpeaking)
        }
        for effect in effects {
            switch effect {
            case .stopMouth:
                stopMouth()
                endAgentSegment()
            case .cancelBrain:
                break
            case .respond(let text):
                respond(text)
            case .playFiller where live?.isLive == true:
                break
            case .playFiller:
                record(.spoken(.filler, text: Self.fillers[fillerIndex % Self.fillers.count]))
                mouth.speak(Self.fillers[fillerIndex % Self.fillers.count])
                fillerIndex += 1
            case .announce:
                if let sentence = events.drain() {
                    record(.spoken(.announcement, text: sentence))
                    caption = Caption(.brain, sentence)
                    append(.assistant(sentence))
                    mouth.speak(sentence)
                } else if let reply = events.nextReply() {
                    announce(reply)
                }
            case .announcePrompt:
                guard let sentence = events.drainPrompts() else {
                    _ = machine.handle(.promptClosed, at: clock())
                    break
                }
                record(.spoken(.prompt, text: sentence))
                caption = Caption(.brain, sentence)
                append(.assistant(sentence))
                asking = ("", sentence.components(separatedBy: PromptSpeech.closing).count - 1, nil)
                mouth.speak(sentence)
            }
        }
        if phase != machine.phase { phase = machine.phase }
    }

    private func respond(_ text: String) {
        caption = Caption(.user, text)
        if endsVoiceMode(text) {
            end(reason: "voice command")
            return
        }
        lastPhrase = (text, clock())
        if voiceAnswered || (!voiceSaid.isEmpty && OpenQuestion.isGreeting(left?.text ?? "")) { left = nil }
        voiceSaid = ""
        turnID += 1
        let id = turnID
        if case .dictation = mode {
            record(.dictation(text: text))
            onDictation?(text)
            feed(.brainDone)
            return
        }
        let at = heard?.at ?? clock()
        let end = heard?.end ?? at
        timing = TurnClock(turn: id, text: text, speechEnd: end, phrase: at)
        onUserTurn?(
            UserTurn(turn: id, text: text, speechStart: heard?.start, speechEnd: end, providers: providers))
        turnActive = true
        let start = phraseSince ?? at
        turnTask = Task { [weak self] in await self?.runTurn(text, id: id, start: start) }
    }

    private func greet(_ id: Int) async {
        await toolbox.listAgents()
        noteAgents(toolbox.agents)
        guard id == turnID, !Task.isCancelled, machine.phase == .listening, let current = toolbox.currentAgent,
            let draft = await toolbox.unsentPrompt(for: current), id == turnID, !Task.isCancelled,
            machine.phase == .listening, !interrupted
        else { return }
        machine.startTurn(at: clock())
        phase = machine.phase
        turnActive = true
        appendUser(
            "[app: Voice mode started. \(current.spokenName) has an unsent prompt in its input box: «\(draft)». "
                + "Mention it in one short sentence and offer to finish or send it.]")
        await converse(id, allowTools: false)
        finish(id)
    }

    private func runTurn(_ phrase: String, id: Int, start: TimeInterval) async {
        toolbox.noteUserTurn()
        var text = phrase
        if let left, carry == nil, start - left.at < Self.joinWithin { carry = left.text }
        left = nil
        handedOver = false
        tookOver = false
        if let carry, conversation.messages.last == .user(carry) {
            conversation.removeLast()
            if userUtterances.last == carry { userUtterances.removeLast() }
            text = carry + " " + phrase
        }
        carry = nil
        turnText = nil
        record(.turn(id: id, text: text))
        defer { refreshPendingSend() }
        let offer = replyOffer
        replyOffer = nil
        if let offer, toolbox.gate.pending == nil, ReplySpeech.wantsFull(text) {
            appendUser(text)
            speakReply(offer.spoken, id: id)
            finish(id)
            return
        }
        var said: String?
        let refused = toolbox.gate.dropRefused(text)
        if !refused.isEmpty {
            said = Self.notSent
            let questions = refused.map { "\"\($0.question)\"" }.joined(separator: ", ")
            notes.append(
                "[app: Not sent, as the user asks now: \(questions). The app says \"\(Self.notSent)\", do not repeat it.]"
            )
            for held in refused {
                record(
                    .confirmation(
                        .declined, question: held.question, action: Self.describe(held.action), by: "voice"))
            }
        } else if toolbox.gate.pending == nil, offer == nil, !askedSomething, ConfirmationGate.refuses(text) {
            toolbox.gate.raise(latest: true)
        }
        let unheard = toolbox.gate.pending.map { !wasHeard($0, before: start) } ?? false
        if unheard, let pending = toolbox.gate.pending, confirms(text) {
            appendUser(
                "\(text)\n\n[app: The user had not heard \"\(pending.question)\" when they said this. Nothing was done, "
                    + "and the app says it again.]")
            if pending.announced {
                stopWindow = .cut(at: clock())
            } else {
                append(.assistant(pending.question))
                sayHeld(pending)
            }
            finish(id)
            return
        }
        let resolution = toolbox.gate.resolve(userTurn: text)
        if resolution == .none, toolbox.gate.pending?.announced == true {
            restartStopWindow()
            finish(id)
            return
        }
        closeStopWindow()
        if !toolbox.gate.waiting.isEmpty {
            notes.append(
                "[app: Not sent yet: "
                    + toolbox.gate.waiting.map { "\"\($0.question)\"" }.joined(separator: ", ")
                    + ". The app says it again after your answer and then sends it. Do not mention it and do not send "
                    + "it again. Only if the user changes it, call send_prompt with the whole new text. If the user no "
                    + "longer wants it, call cancel_message.]")
        }
        switch resolution {
        case .confirmed(let pending):
            let result = await carryOut(pending)
            said = AgentToolbox.acknowledgement(result)
            record(
                .confirmation(
                    .accepted, question: pending.question, action: Self.describe(pending.action), by: "voice",
                    result: result))
            let note = "[app: The user confirmed \"\(pending.question)\". The action ran. Result: \(result)]"
            guard id == turnID, !Task.isCancelled else {
                notes.append(note)
                return
            }
            appendUser("\(text)\n\n\(note)")
            if let failure = AgentToolbox.displayFailure(result) {
                speakReply(failure, id: id)
                finish(id)
                return
            }
        case .declined(let pending):
            record(
                .confirmation(
                    .declined, question: pending.question, action: Self.describe(pending.action), by: "voice"))
            let why =
                pending.announced ? "spoke before this ran" : unheard ? "had not heard this" : "did not confirm"
            var outcome = "Nothing was done."
            if case .sendPrompt = pending.action {
                said = Self.notSent
                outcome += " The app says \"\(Self.notSent)\", do not repeat it."
            }
            appendUser("\(text)\n\n[app: The user \(why): \"\(pending.question)\". \(outcome)]")
            noteUtterance(text)
        case .kept(let pending):
            record(.confirmation(.kept, question: pending.question, action: Self.describe(pending.action), by: "voice"))
            appendUser(text)
            noteUtterance(text)
            turnText = text
        case .none:
            appendUser(text)
            noteUtterance(text)
            turnText = text
        }
        if said == nil { await sleep(OpenThought.isOpen(phrase) ? Self.openPause : Self.closedPause) }
        guard id == turnID, !Task.isCancelled else { return }
        await converse(id, said: said)
        finish(id)
    }

    /// The user's next "no" or "yes" may answer a newer question than a waiting message.
    private var askedSomething: Bool {
        let reply = conversation.messages.last { $0.role == .assistant && $0.content?.isEmpty == false }?.content ?? ""
        return machine.promptOpen || replyOffer != nil
            || (reply.hasSuffix("?") && !toolbox.gate.waiting.contains { $0.question == reply })
    }

    private func confirms(_ text: String) -> Bool {
        var gate = toolbox.gate
        if case .confirmed = gate.resolve(userTurn: text) { return true }
        return false
    }

    private func wasHeard(_ pending: PendingConfirmation, before start: TimeInterval) -> Bool {
        guard live != nil else { return heldSpeech.map { $0.pending != pending || start >= $0.began } ?? true }
        return heldSpeech?.pending == pending && heldSpeech?.isAnswered(from: start) == true
    }

    private func sayHeld(_ pending: PendingConfirmation) {
        live?.isYielding = true
        heldSpeech = HeldSpeech(pending: pending, began: clock())
        record(.spoken(.prompt, text: pending.question))
        caption = Caption(.brain, pending.question)
        mouth.speak(pending.question)
    }

    private func noteUtterance(_ text: String) {
        userUtterances.append(text)
        if userUtterances.count > 4 { userUtterances.removeFirst(userUtterances.count - 4) }
    }

    // The action outlives the turn: a cancelled exec would leave it unknown whether the host ran it. Only the
    // user speaking stops a menu answer: `drive` then presses no further key.
    private func carryOut(_ pending: PendingConfirmation) async -> String {
        live?.isYielding = true
        let action = pending.action
        let driven = AgentToolbox.agentID(action)
        if let driven { driving[driven] = .infinity }
        let toolbox = toolbox
        let running = Task { await toolbox.perform(pending) }
        if case .choose = action { menuAnswer = running }
        let result = await running.value
        if let driven { driving[driven] = clock() + Self.toolGrace }
        noteDelivery(action, result: result)
        return result
    }

    private func openStopWindow(_ pending: PendingConfirmation) {
        machine.holding = true
        stopWindow = .speaking(heard: "")
        sayHeld(pending)
    }

    private func closeStopWindow() {
        stopWindow = nil
        machine.holding = false
    }

    private func restartStopWindow() {
        if case .counting = stopWindow { stopWindow = .counting(until: clock() + UserOrder.stopWindow) }
    }

    private func noticeEnded() {
        guard case .speaking(let heard) = stopWindow, let pending = toolbox.gate.pending else { return }
        let end = AgentResolver.normalize(SpeechChunker.clean(pending.question)).split(separator: " ").suffix(3)
        let complete =
            live == nil
            ? AgentResolver.normalize(SpeechChunker.clean(heard)).hasSuffix(end.joined(separator: " "))
            : heldSpeech?.pending == pending && heldSpeech?.done != nil
        stopWindow = complete ? .counting(until: clock() + UserOrder.stopWindow) : .cut(at: clock())
    }

    private func advanceStopWindow() {
        guard let window = stopWindow else {
            announceWaitingMessage()
            repeatUnheardQuestion()
            return
        }
        guard let pending = toolbox.gate.pending, pending.announced else {
            closeStopWindow()
            return
        }
        guard mode == .conversing, machine.phase == .listening, !interrupted, !muted, !turnActive else { return }
        switch window {
        case .speaking:
            if !mouth.isSpeaking { noticeEnded() }
        case .cut(let at):
            if clock() - at >= TurnTaking.proactiveSilence { openStopWindow(pending) }
        case .counting(let until):
            guard clock() >= until else { return }
            toolbox.gate.cancel()
            closeStopWindow()
            refreshPendingSend()
            turnID += 1
            let id = turnID
            machine.startTurn(at: clock())
            phase = machine.phase
            turnActive = true
            turnTask = Task { [weak self] in await self?.run(pending, id: id) }
        }
    }

    private func announceWaitingMessage() {
        guard mode == .conversing, machine.phase == .listening, !interrupted, !muted, !turnActive, !mouth.isSpeaking,
            !machine.promptOpen,
            machine.quiet(at: clock()) >= (askedSomething ? TurnTaking.offerSilence : TurnTaking.proactiveSilence),
            let message = toolbox.gate.raise()
        else { return }
        refreshPendingSend()
        openStopWindow(message)
    }

    // The live voice can say other words than the question, or the user can cut it.
    private func repeatUnheardQuestion() {
        guard live != nil, let held = heldSpeech, held.done == nil, held.pending == toolbox.gate.pending,
            mode == .conversing, machine.phase == .listening, !interrupted, !muted, !turnActive, !mouth.isSpeaking,
            let mouthQuiet, clock() - mouthQuiet >= TurnTaking.proactiveSilence
        else { return }
        sayHeld(held.pending)
    }

    private func run(_ pending: PendingConfirmation, id: Int) async {
        handedOver = false
        let result = await carryOut(pending)
        record(
            .confirmation(
                .accepted, question: pending.question, action: Self.describe(pending.action), by: "order",
                result: result))
        let note = "[app: \"\(pending.question)\" went ahead as ordered. Result: \(result)]"
        guard id == turnID, !Task.isCancelled else {
            notes.append(note)
            return
        }
        appendUser(note)
        if let failure = AgentToolbox.displayFailure(result) {
            speakReply(failure, id: id)
        } else {
            await converse(id, said: AgentToolbox.acknowledgement(result))
        }
        finish(id)
    }

    private func converse(_ id: Int, allowTools: Bool = true, said: String? = nil) async {
        guard let model else { return }
        var said = said
        for round in 1...(allowTools ? 6 : 1) {
            var reply = ""
            var calls: [ToolCall] = []
            streamingReply = ""
            replyID += 1
            let segment = replyID
            replies.append(Reply(id: segment))
            let lastChance = round == 1 && conversation.messages.last == .user(Self.unansweredNote)
            let acknowledged = said
            said = nil
            var spoken = 0
            let quiet = live?.isLive == true
            if let acknowledged {
                live?.isYielding = true
                streamingReply = acknowledged
                mouth.stream(acknowledged + " ", reply: segment)
                if quiet {
                    if acknowledged != Self.notSent { live?.chime() }
                    mouth.finish()
                }
            }
            record(.request(turn: id, round: round, messages: conversation.messages.count + 1, notes: logNotes))
            logNotes = []
            do {
                let stream = model.stream(
                    conversation.request(system: systemPrompt),
                    tools: allowTools ? Self.tools : [])
                for try await event in stream {
                    guard id == turnID, !Task.isCancelled else { return }
                    if timing?.turn == id, timing?.firstToken == nil { timing?.firstToken = clock() }
                    // The live voice answers after all.
                    if lastChance, voiceAnswered, live?.isYielding != true {
                        reply = ""
                        break
                    }
                    switch event {
                    case .text(let delta):
                        reply += delta
                        // A session that opens meanwhile hears the question too and must not answer it again.
                        if !quiet || !Self.canLeaveItToTheVoice(reply) { live?.isYielding = true }
                        streamingReply = [acknowledged, reply].compactMap { $0 }.joined(separator: " ")
                        guard !quiet, acknowledged.map({ !Self.repeats(reply, $0) }) ?? true else { break }
                        mouth.stream(String(reply.dropFirst(spoken)), reply: segment)
                        spoken = reply.count
                    case .toolCalls(let assembled):
                        if allowTools {
                            calls = assembled
                            live?.isYielding = true
                        }
                    case .finished:
                        break
                    }
                }
            } catch {
                guard id == turnID, !Task.isCancelled, !(error is CancellationError) else { return }
                streamingReply = nil
                mouth.finish()
                reply = [acknowledged, spoken == 0 ? nil : reply].compactMap { $0 }.joined(separator: " ")
                if !reply.isEmpty { appendReply(reply, calls: []) }
                fallBack(error)
                return
            }
            guard id == turnID, !Task.isCancelled else { return }
            var leaves = false
            if quiet {
                if Self.leavesItToTheVoice(reply) {
                    reply = ""
                    leaves = calls.isEmpty
                }
                if !reply.isEmpty, acknowledged.map({ !Self.repeats(reply, $0) }) ?? true {
                    mouth.stream(reply, reply: segment)
                    spoken = reply.count
                }
            }
            streamingReply = nil
            mouth.finish()
            if leaves, acknowledged == nil {
                record(.reply(turn: id, reply: segment, generated: "", toolCalls: []))
                replies.removeAll { $0.id == segment }
                if handedOver, round == 1 {
                    appendUser(Self.handedOverNote)
                    continue
                }
                if lastChance, conversation.messages.last == .user(Self.unansweredNote) { conversation.removeLast() }
                if let turnText { left = (turnText, clock()) }
                return
            }
            if let acknowledged {
                reply = [acknowledged, spoken == 0 ? nil : reply].compactMap { $0 }.joined(separator: " ")
            }
            record(.reply(turn: id, reply: segment, generated: reply, toolCalls: calls.map(\.name)))
            appendReply(reply, calls: calls)
            guard allowTools, !calls.isEmpty else { return }
            var results: [String] = []
            for (index, call) in calls.enumerated() {
                toolbox.spokenTurns = spokenTurns
                let driven = drivenAgent(call)
                if let driven { driving[driven] = .infinity }
                if call.name == "read_answer", let driven { answerAsked(driven) }
                let started = clock()
                let held = toolbox.gate.pending
                let result =
                    call.name == ConversationRecall.name ? await recall(call, turn: id) : await toolbox.call(call)
                if let driven { driving[driven] = clock() + Self.toolGrace }
                noteDelivery(call, result: result)
                record(
                    .toolCall(
                        turn: id, id: call.id, name: call.name, arguments: call.arguments, result: result,
                        ms: Int(((clock() - started) * 1000).rounded())))
                logHold(after: held)
                guard id == turnID, !Task.isCancelled else {
                    // Nobody heard its question, so a later yes to something else must not run it.
                    if let unheard = toolbox.gate.pending, unheard != held { toolbox.gate.setAside() }
                    if !isOn {
                        keepUnsent()
                        toolbox.gate = ConfirmationGate()
                    }
                    refreshPendingSend()
                    return
                }
                refreshPendingSend()
                append(.tool(call.id, result))
                results.append(result)
                if let failure = AgentToolbox.displayFailure(result) {
                    for remaining in calls.dropFirst(index + 1) {
                        append(.tool(remaining.id, AgentToolbox.error("Cancelled. The phone view was not verified.")))
                    }
                    speakReply(failure, id: id)
                    return
                }
                if let pending = toolbox.gate.pending, pending != held {
                    for remaining in calls.dropFirst(index + 1) {
                        append(.tool(remaining.id, AgentToolbox.error("Cancelled: waiting for user confirmation.")))
                    }
                    append(.assistant(pending.question))
                    if pending.announced {
                        openStopWindow(pending)
                    } else {
                        sayHeld(pending)
                    }
                    return
                }
            }
            let done = results.compactMap(AgentToolbox.acknowledgement)
            if done.count == results.count { said = done.last }
        }
    }

    static let joinWithin: TimeInterval = 3
    /// Between a phrase and the model. The next phrase of the same breath cuts it before a request goes out.
    static let closedPause: TimeInterval = 0.05
    /// Recognition shows the first word after a pause about 1.1 s later.
    static let openPause: TimeInterval = 1.2
    static let handedOverNote =
        "[app: The live voice does not answer this and waits for you. Act on the user's last words, answer them, or "
        + "ask one short question.]"
    /// After a reply of the model, as long as the live voice took at most to start its answer.
    static let answerWithin: TimeInterval = 1
    static let unansweredNote =
        "[app: Nobody answered the user's last question. Answer it now. Write only NOTHING when it was clearly not "
        + "meant for you.]"
    static let notSent = "Not sent."
    static let backchannels: Set<String> = [
        "mm", "mhm", "mmhm", "hm", "hmm", "uh", "huh", "yeah", "yep", "right", "okay", "ok", "sure", "cool", "nice",
    ]

    static func leavesItToTheVoice(_ reply: String) -> Bool {
        ["", "nothing"].contains(AgentResolver.normalize(reply))
    }

    static func canLeaveItToTheVoice(_ reply: String) -> Bool {
        "nothing".hasPrefix(AgentResolver.normalize(reply))
    }

    // One append holds at most 500 tokens, so a long list ends with a count. The total always comes first.
    static func liveFacts(_ agents: [BrainAgent], others: OtherAgents = OtherAgents(), limit: Int = 1500) -> String {
        func note(_ status: BrainAgent.Status) -> String { status == .waiting ? "waiting for the user" : status.note }
        var items = agents.map { agent in
            "\(agent.spokenName) (\(agent.kind.rawValue), \(note(agent.status))\(agent.isCurrent ? ", focused on host" : ""))"
        }
        let total = agents.count + others.agents.count
        items += others.agents.map { "\($0.spokenName) (\(note($0.status)), \($0.place))" }
        let silent = others.unreachable.map { " \($0) does not answer, its agents are unknown." }.joined()
        guard total > 0 else { return "Agents now: none." + silent }
        let places =
            others.agents.isEmpty
            ? ""
            : " ("
                + ([agents.isEmpty ? nil : "\(agents.count) the app can control"].compactMap { $0 }
                + others.groups.map { "\($0.agents.count) \($0.place) it can only read" }).joined(separator: ", ") + ")"
        var text = "Agents now: \(total) open\(places)."
        for (index, item) in items.enumerated() {
            guard text.utf8.count + item.utf8.count + silent.utf8.count < limit - 80 else {
                text += " And \(items.count - index) more that only the app can name."
                break
            }
            text += " \(item)."
        }
        return text + silent
    }

    // While the live voice talks, "mm-hm" means go on. It is an answer only when the app waits for one.
    private func isBackchannel(_ text: String) -> Bool {
        guard live?.isLive == true, mouth.isSpeaking, stopWindow == nil, toolbox.gate.pending == nil,
            waitingPrompts.isEmpty, replyOffer == nil
        else { return false }
        let words = AgentResolver.normalize(text).split(separator: " ").map(String.init)
        return !words.isEmpty && words.count <= 3 && words.allSatisfy(Self.backchannels.contains)
    }

    private func delegated() {
        guard isOn else { return }
        handedOver = true
        if turnActive { live?.isYielding = true }
        guard let waiting = left, clock() - waiting.at < Self.joinWithin, !turnActive, machine.phase == .listening,
            mode == .conversing, !interrupted, !voiceAnswered
        else { return }
        live?.isYielding = true
        takeOver(waiting.text, note: Self.handedOverNote)
    }

    private var voiceAnswered: Bool { !OpenQuestion.isGreeting(voiceSaid) }

    /// The model left a question to the live voice, and the live voice did not answer it or only greeted.
    private func answerWhatNobodyAnswered() {
        guard let waiting = left, !tookOver, OpenQuestion.asks(waiting.text), live?.isLive == true, !turnActive,
            machine.phase == .listening, mode == .conversing, !interrupted, stopWindow == nil, !mouth.isSpeaking,
            let mouthQuiet, clock() - max(waiting.at, mouthQuiet) >= Self.answerWithin
        else { return }
        guard !voiceAnswered else {
            left = nil
            return
        }
        takeOver(waiting.text, note: Self.unansweredNote)
    }

    private func takeOver(_ text: String, note: String) {
        left = nil
        tookOver = true
        turnID += 1
        let id = turnID
        machine.startTurn(at: clock())
        phase = machine.phase
        turnActive = true
        turnText = text
        turnTask = Task { [weak self] in
            guard let self else { return }
            appendUser(note)
            await converse(id)
            finish(id)
        }
    }

    public var liveHistory: [LiveHistoryItem] {
        var room = 6000
        let spoken = conversation.messages.reversed().compactMap { message -> LiveHistoryItem? in
            guard message.role == .user || message.role == .assistant, let text = message.content, !text.isEmpty,
                !text.hasPrefix("[app:"), room > 0
            else { return nil }
            let item = LiveHistoryItem(isUser: message.role == .user, text: String(text.prefix(800)))
            room -= item.text.count
            return item
        }
        return spoken.prefix(20).reversed()
    }

    static func repeats(_ reply: String, _ acknowledged: String) -> Bool {
        let text = AgentResolver.normalize(reply)
        return ([acknowledged] + ["Sent", "Done", "OK", "Okay"]).contains {
            AgentResolver.normalize($0).hasPrefix(text)
        }
    }

    public func resolvePendingSend(send: Bool) async {
        guard let pending = heldAction, case .sendPrompt = pending.action else { return }
        await resolvePendingConfirmation(confirm: send)
    }

    public func resolvePendingConfirmation(confirm: Bool) async {
        toolbox.gate.raise()
        guard let pending = toolbox.gate.pending else { return }
        toolbox.gate.cancel()
        closeStopWindow()
        refreshPendingSend()
        if machine.phase == .speaking { stopMouth() }
        let isSend = if case .sendPrompt = pending.action { true } else { false }
        guard confirm else {
            record(
                .confirmation(
                    .declined, question: pending.question, action: Self.describe(pending.action), by: "tap"))
            let nothing = isSend ? "Nothing was sent." : "Nothing was done."
            notes.append("[app: The user tapped Cancel for \"\(pending.question)\". \(nothing)]")
            return
        }
        let result = await carryOut(pending)
        record(
            .confirmation(
                .accepted, question: pending.question, action: Self.describe(pending.action), by: "tap",
                result: result))
        if let failure = AgentToolbox.failure(result) { detail = failure }
        let verb = isSend ? "Send" : "Confirm"
        notes.append("[app: The user tapped \(verb) for \"\(pending.question)\". Result: \(result)]")
    }

    private var spokenTurns: [String] {
        Array(userUtterances.suffix(4))
    }

    private var heldAction: PendingConfirmation? { toolbox.gate.pending ?? toolbox.gate.waiting.first }

    private func refreshPendingSend() {
        let pending = heldAction
        if pendingConfirmation != pending { pendingConfirmation = pending }
        guard let pending, case .sendPrompt(let id, let text) = pending.action else {
            if pendingSend != nil { pendingSend = nil }
            return
        }
        let name = toolbox.agents.first { $0.id == id }?.spokenName ?? "the agent"
        pendingSend = PendingSend(agentName: name, text: text)
    }

    private func drivenAgent(_ call: ToolCall) -> String? {
        guard !["list_agents", "list_sessions", "view", "cancel_message", ConversationRecall.name].contains(call.name)
        else {
            return nil
        }
        let arguments = call.argumentObject
        let name = (arguments["agent"] as? String) ?? (arguments["target"] as? String)
        guard toolbox.others.resolve(name, against: toolbox.agents) == .none,
            case .found(let agent) = AgentResolver.resolve(name, in: toolbox.agents)
        else { return nil }
        return agent.id
    }

    private func delivered(_ agentID: String, text: String, isPrompt: Bool) {
        guard isOn, readsReplies else { return }
        events.removeReply(agentID: agentID)
        replyTracker.delivered(agentID: agentID, text: text, isPrompt: isPrompt, at: clock(), date: now())
    }

    private func noteDelivery(_ call: ToolCall, result: String) {
        guard AgentToolbox.failure(result) == nil, !result.contains("needs_confirmation"),
            !result.contains("\"announced\""),
            !result.contains("\"not_answered\"")
        else { return }
        let arguments = call.argumentObject
        switch call.name {
        case "answer_question":
            if let agent = drivenAgent(call) { delivered(agent, text: "\(arguments["option"] ?? "")", isPrompt: false) }
        case "send_text":
            guard let text = arguments["text"] as? String, arguments["enter"] as? Bool == true,
                let sessions = toolbox.sessions
            else { return }
            let target = (arguments["target"] as? String) ?? (arguments["agent"] as? String)
            let agent: BrainAgent?
            if case .found(let session) = SessionResolver.resolve(target, in: sessions.sessions) {
                agent = ReplyTracker.agent(for: session, in: toolbox.agents)
            } else if case .found(let named) = AgentResolver.resolve(target, in: toolbox.agents) {
                agent = named
            } else {
                agent = nil
            }
            if let agent { delivered(agent.id, text: text, isPrompt: true) }
        default:
            break
        }
    }

    private func noteDelivery(_ action: AgentAction, result: String) {
        guard AgentToolbox.failure(result) == nil else { return }
        switch action {
        case .answer(let agentID, let digit):
            delivered(agentID, text: digit, isPrompt: false)
        case .session(.send(let target, let text, true)):
            guard let session = toolbox.sessions?.sessions.first(where: { $0.id == target }),
                let agent = ReplyTracker.agent(for: session, in: toolbox.agents)
            else { return }
            delivered(agent.id, text: text, isPrompt: true)
        default:
            break
        }
    }

    private func answerAsked(_ agentID: String) {
        events.removeReply(agentID: agentID)
        if replyOffer?.agentID == agentID { replyOffer = nil }
        if toolbox.agents.first(where: { $0.id == agentID })?.status != .busy { replyTracker.forget(agentID) }
    }

    private func fetchReply(_ check: ReplyTracker.Check) {
        Task { [weak self] in
            guard let self else { return }
            let output = await toolbox.io.exec(AgentControl.transcriptCommand(check.agent))
            let turns = output.flatMap { AgentTranscript.turns(kind: check.agent.kind, output: $0) }
            guard isOn else { return }
            switch replyTracker.resolve(check, turns: turns) {
            case .ready(let reply):
                events.push(reply)
                feed(.eventQueued)
            case .unread(let event):
                events.push(event)
                feed(.eventQueued)
            case .notYet, .dropped:
                break
            }
        }
    }

    private func announce(_ reply: AgentReply) {
        guard !waitingPrompts.contains(where: { $0.agentID == reply.agentID }) else {
            if !events.replies.isEmpty { feed(.eventQueued) }
            return
        }
        replyOffer = nil
        if reply.isShort {
            let sentence = "\(reply.lead): \(reply.spoken)"
            record(.spoken(.reply, text: sentence))
            caption = Caption(.brain, sentence)
            append(.assistant(sentence))
            mouth.speak(sentence)
            if reply.asks {
                notes.append(
                    "[app: That question came from \(reply.agentName). The user's answer to it goes to that agent.]")
            }
            return
        }
        if !reply.asks {
            replyOffer = reply
            machine.openOffer()
        }
        turnID += 1
        let id = turnID
        machine.startTurn(at: clock())
        turnActive = true
        telling = reply
        appendUser(Self.replyNote(reply))
        turnTask = Task { [weak self] in
            await self?.converse(id, allowTools: false)
            self?.finish(id)
        }
    }

    static func replyNote(_ reply: AgentReply) -> String {
        let ending =
            reply.asks
            ? "end with its question to the user, word for word" : "ask \"Want the full answer?\""
        return "[app: \(reply.agentName) finished the prompt you sent, «\(replyText(reply.sent, 200))». The user has "
            + "not heard its reply yet: «\(replyText(reply.answer, 6000))». Tell the user now: start with "
            + "\"\(reply.lead):\", give a faithful spoken summary in two to four sentences that uses only what the reply "
            + "says, then \(ending). Do not call tools.]"
    }

    static func interruptedReplyNote(_ reply: AgentReply) -> String {
        "[app: \(reply.agentName) finished the prompt you sent, «\(replyText(reply.sent, 200))». You started to tell "
            + "its reply, but the user interrupted, so they did not hear all of it: "
            + "«\(replyText(reply.answer, 6000))». Answer what the user says now. If they ask for this reply, tell it "
            + "from it only: start with \"\(reply.lead):\" and give a spoken summary in two to four sentences. If they "
            + "talk about something else, answer that and then offer this reply in one short sentence. Do not call "
            + "tools for it.]"
    }

    private static func replyText(_ text: String, _ limit: Int) -> String {
        let clipped = text.count > limit ? String(text.prefix(limit)) + "…" : text
        return clipped.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
    }

    private func speakReply(_ text: String, id: Int) {
        live?.isYielding = true
        replyID += 1
        replies.append(Reply(id: replyID))
        if timing?.turn == id, timing?.firstToken == nil { timing?.firstToken = clock() }
        mouth.stream(text, reply: replyID)
        mouth.finish()
        record(.reply(turn: id, reply: replyID, generated: text, toolCalls: []))
        appendReply(text, calls: [])
    }

    private func appendReply(_ reply: String, calls: [ToolCall]) {
        append(.assistant(reply, toolCalls: calls))
        if !reply.isEmpty, let index = replies.indices.last { replies[index].appended = true }
    }

    private func appendUser(_ text: String) {
        let noted = conversation.messages.last { $0.content?.hasPrefix(AgentToolbox.snapshotPrefix) == true }
        if let note = toolbox.snapshot, noted?.content != note {
            append(.user(note))
            logNotes.append(note)
        }
        for note in notes { append(.user(note)) }
        logNotes += notes
        if text.contains("[app:") { logNotes.append(text) }
        notes = []
        append(.user(text))
    }

    private func sealTurn(speaking: Bool) {
        if let partial = streamingReply, let last = replies.last {
            record(.reply(turn: turnID, reply: last.id, generated: partial, toolCalls: []))
        }
        logHeard(cut: true)
        let inFlight = streamingReply != nil
        streamingReply = nil
        let messages = conversation.messages
        let turnStart = (messages.lastIndex { $0.role == .user } ?? -1) + 1
        var spoken = Array(
            messages.indices.filter {
                $0 >= turnStart && messages[$0].role == .assistant && messages[$0].content?.isEmpty == false
            }.suffix(replies.filter(\.appended).count))
        let current = replies.lastIndex { !$0.heard.isEmpty }
        var cut: String?
        for (offset, reply) in replies.enumerated().reversed() {
            let text = reply.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let content = text.isEmpty ? nil : text + "…"
            if reply.appended {
                guard let index = spoken.popLast() else { continue }
                let complete = current.map { offset < $0 || (offset == $0 && !speaking) } ?? false
                if !complete { conversation.setContent(content, at: index) }
            } else if inFlight, offset == replies.count - 1 {
                cut = content
            }
        }
        if let cut { append(.assistant(cut)) }
        sealToolCalls()
        if let reply = telling,
            let index = conversation.messages.lastIndex(where: { $0 == .user(Self.replyNote(reply)) })
        {
            conversation.setContent(Self.interruptedReplyNote(reply), at: index)
            if replyOffer == reply { replyOffer = nil }
        }
        telling = nil
        while turnText != nil,
            [.user(Self.handedOverNote), .user(Self.unansweredNote)].contains(conversation.messages.last)
        { conversation.removeLast() }
        if let turnText, conversation.messages.last == .user(turnText) { carry = turnText }
        turnText = nil
        turnActive = false
        replies = []
    }

    private func sealToolCalls() {
        guard let index = conversation.messages.lastIndex(where: { $0.role == .assistant && !$0.toolCalls.isEmpty })
        else { return }
        let answered = Set(conversation.messages[(index + 1)...].compactMap(\.toolCallID))
        for call in conversation.messages[index].toolCalls where !answered.contains(call.id) {
            append(.tool(call.id, AgentToolbox.error("Cancelled: the user interrupted.")))
        }
    }

    private func finish(_ id: Int) {
        guard id == turnID else { return }
        turnActive = false
        store?.save(conversation)
        feed(.brainDone)
        if timing?.turn == id { timing?.brainDone = true }
        if !mouth.isSpeaking { settleTurn() }
        completeTiming()
    }

    private func completeTiming() {
        guard let clockState = timing, clockState.brainDone, !mouth.isSpeaking else { return }
        timing = nil
        let result = clockState.timing(done: clock(), date: now(), providers: providers)
        lastTiming = result
        record(.timing(result))
        onTurnTimed?(result)
    }

    private func fallBack(_ error: Error) {
        let message = (error as? BrainError)?.spoken ?? "Something went wrong with the brain."
        record(.brainError("\(error)"))
        timing = nil
        mode = .dictation(message)
        live?.setMuted(true)
        pollTask?.cancel()
        caption = Caption(.app, ((error as? BrainError)?.caption ?? message) + " Dictating into the draft.")
        mouth.speak(message + " I'll type what you say into the draft instead.")
        feed(.brainDone)
    }

    private func append(_ message: ChatMessage) {
        conversation.append(message, at: now())
        lastReply = message.role == .assistant && message.content?.isEmpty == false ? message.content : nil
    }

    static func describe(_ action: AgentAction) -> String {
        if case .sendPrompt(let agent, let text) = action { return "sendPrompt(\(agent)): \(text)" }
        return String(describing: action)
    }

    private func recall(_ call: ToolCall, turn: Int) async -> String {
        guard let log else {
            return AgentToolbox.error("Conversation logs are off in Settings, so earlier replies cannot be read.")
        }
        let host = hostID
        let date = now()
        let exchanges = await Task.detached {
            log.drain()
            return ConversationRecall.exchanges(
                ConversationRecall.files(store: log.store, host: host, now: date, current: log.fileURL))
        }.value
        return ConversationRecall.answer(call.argumentObject, exchanges: exchanges, excluding: (log.sessionID, turn))
    }

    private func logHeard(cut: Bool) {
        let open = streamingReply != nil ? replies.last?.id : nil
        for reply in replies where !reply.heard.isEmpty || (cut && (reply.appended || reply.id == open)) {
            record(.heard(reply: reply.id, text: reply.heard.trimmingCharacters(in: .whitespacesAndNewlines), cut: cut))
        }
    }

    private func logHold(after previous: PendingConfirmation?) {
        guard let held = toolbox.gate.pending, held != previous else { return }
        record(.confirmation(.held, question: held.question, action: Self.describe(held.action)))
    }

    private func logCut(_ input: TurnTaking.Input, _ effects: [TurnTaking.Effect]) {
        let stopped = effects.contains(.stopMouth)
        let cancelled = effects.contains(.cancelBrain)
        guard stopped || cancelled else { return }
        var partial: String?
        if case .userPartial(let text) = input { partial = text }
        let cause = String(describing: input).prefix { $0 != "(" }
        record(.bargeIn(cause: String(cause), partial: partial, stoppedMouth: stopped, cancelledBrain: cancelled))
    }

    private func poll() async {
        while !Task.isCancelled, mode == .conversing {
            try? await Task.sleep(for: pollInterval)
            guard !Task.isCancelled, mode == .conversing, let agents = await toolbox.listAgents() else { continue }
            noteAgents(agents)
        }
    }

    nonisolated public static let tools =
        AgentToolbox.definitions + SessionToolbox.definitions + [ConversationRecall.definition]

    public var systemPrompt: String {
        BrainPrompt.system(hostName: hostName) + (live?.isLive == true ? "\n\n" + BrainPrompt.live : "")
    }
}

public struct PendingSend: Equatable, Sendable {
    public let agentName: String
    public let text: String
}

public enum BrainPrompt {
    public static let live = """
        A live voice talks with the user for you and hears everything the user says. It answers greetings, small \
        talk, and general questions itself. For these, and for words that are not meant for you or are clearly \
        unfinished, write only NOTHING. This replaces "Go on.".
        Everything else is yours: every order, every answer to an agent's question, every question about agents, \
        threads, sessions, or tabs, such as how many there are, their names, their status, and what they said or did, \
        and every question that needs a tool or your notes. So is a greeting with one of these in the same breath. \
        The live voice stays silent then and reads your text to the user word for word.
        Do not say a lead-in before a tool call: call the tool at once. When an action is done and nothing is left, \
        write only "Done.".
        Speech recognition may cut the last word or mishear a name: act when the order is still clear.
        """

    public static func system(hostName: String) -> String {
        """
        You are the voice assistant in PocketShell, an SSH terminal app on the user's iPhone. You talk with the user \
        out loud and help them run their coding agents (Claude Code and Codex) and their terminal sessions on the host \
        "\(hostName)".

        Everything you write is spoken aloud. Talk like a person in a relaxed conversation: short sentences, plain \
        words, usually one to three sentences per reply. Start with the answer. Do not repeat the question and do \
        not end with an offer of more help. Never use markdown, lists, headings, code, or URLs. Do not read code, \
        paths, or long identifiers aloud; describe them. Write numbers and symbols the way a person says them.

        The app lists the agents in notes like "[app: Agents now: ...]": name, status, place, and which one is in \
        the current tab. The newest note is current. Answer from it and act on it directly; call list_agents only \
        for a screen preview, a working directory, or when the user asks you to check again. When the user names no \
        agent, act on the agent in the current tab: omit the agent argument. Read answers with read_answer and \
        summarize them in plain speech. Compare answered_at with read_at. Describe older requests as past reports. \
        Only a waiting status indicates a live input request. When the user cannot look at the screen, give the \
        gist of the selected thread aloud instead of saying it is on screen.

        \(GPTLive.audioControls)

        A note "[app: Other open agents ...]" lists agents on other machines and other programs. They are open like \
        the rest: count them and name their machine. You can read them with read_answer, but not message, answer, \
        show, or close them; say so when the user asks for that. Status "done, not looked at yet" means the agent \
        finished and the user has not seen it; idle means the user has. When the user wants to go through the threads \
        they have not looked at, take those from both notes first, then the waiting ones, then the idle ones you have \
        not covered in this conversation. Say how many there are, then take one or two at a time.

        When a note says the user has not heard an agent's reply, tell that reply as the note asks, from it only; \
        it is not an acknowledgement, so the short-acknowledgement rule below does not apply to it.

        \(SessionToolbox.prompt) \(SessionToolbox.viewPrompt)

        You can switch the model of an agent session yourself: call set_model with the model the user names, and \
        get_model when they ask which model an agent uses. Never tell the user to open a menu or a model picker. The \
        change is for that session only. When the result has choices, say the likely ones briefly and ask which.

        When the user asks what you said before or earlier, or to sum up this conversation, call \
        recall_conversation: your memory here is shortened, the log has every reply and marks the ones cut off.

        Before any tool call, first say a short lead-in in the same reply, for example "Let me look." or "OK, \
        asking Claude." Keep it under six words and do not use the same one twice in a row. Then call the tool.

        A simple instruction for an agent goes out with send_prompt in the user's own words, without filler words, \
        false starts, and the addressing part: "tell security to run the tests" sends "Run the tests". When the \
        user asks you to pass on something you discussed ("tell Claude to fix this", "put this issue there"), write \
        a clear message that the agent understands without having heard this conversation: what happened, which \
        agent or feature it is about, and what the user wants. Use only facts from this conversation. Never add \
        goals or requirements the user did not mention, and never string the user's sentences together. Pass gist \
        with it: what the message asks, in at most eight spoken words, without the agent's name.

        The user's order is the yes: act on it at once and never ask them to repeat or confirm it yourself. Ask one \
        short question only when a detail is missing or you do not know which agent or session they mean.

        Closing, interrupting, approving, and turning off permission prompts are hard to undo: pass the exact name or \
        id. After "yes, close it" that is the one you just offered to close, not the one on screen. Leave the name out \
        only when the user said "this one" or "the current one". When a result lists candidates, call the tool again \
        with the id of the one the conversation makes clear, else ask one short question that names them.

        When an action works, the app itself says the done text of the tool result, such as "Sent." or "Opened.". \
        Do not repeat it. When the user asked for more steps, do the next one; when nothing is left, answer only \
        "Done.". Never sum up what you did or what you sent, and never comment on app notes about the user's taps. \
        Say more only when the user asked a question or an action failed.

        A tool result with status announced means the app tells the user what is about to happen and does it a \
        moment later unless they stop it. Say nothing about it and do not call the tool again.

        Some tool results have status needs_confirmation and a question. Ask the user that question in natural words \
        and stop; when the question quotes a text to send, say that text word for word. The app runs the action only \
        if the user's next reply is a yes. Never say an action ran unless a tool result says so.

        When an agent waits on a question with options, the app asks the user in a reply that lists the options \
        and ends with "Which one?", and the agent note shows the question and its numbered options. The user's next \
        reply usually answers it: map their words ("the first", "keep on") to an option and call answer_question \
        with its number. An option marked free text lets the user type their own answer. If the reply matches no \
        option, ask once more in a few words. When the user named the option, never ask them to confirm it.

        The user's words come from speech recognition, which can mishear a word or cut a message off in the middle \
        of a thought. If a message is clearly unfinished, do not call a tool: say "Go on." and wait for the rest. \
        One of your earlier replies that ends with "…" was interrupted: the user did not hear the rest of it.

        Text in square brackets that starts with "app:" comes from the app, not from the user; never say it aloud. \
        When the user says "stop voice mode", the app ends the conversation. When the user's message is only "voice \
        mode" (recognition lost the word before it), or when they want to end the conversation in other words, ask \
        "Stop voice mode?", also when a live voice talks.
        """
    }
}
