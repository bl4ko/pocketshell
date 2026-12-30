#if !os(watchOS)
    @preconcurrency import AVFoundation
    import Foundation

    /// A voice that talks with the user on its own and also says what the app hands it.
    @MainActor
    public protocol LiveTalker: AnyObject {
        var isLive: Bool { get }
        var onDelegation: (() -> Void)? { get set }
        /// While on, the app answers the user and the voice's own words are not heard.
        var isYielding: Bool { get set }
        func share(_ facts: String)
        func wake()
        func setMuted(_ on: Bool)
        func chime()
        /// Reports the part of the current text that was already spoken, before `stop()` cuts it.
        func reportSpoken()
        /// During `.heard` and `.idle` of this voice: how long ago its last sound ended. 0 at any other time.
        var lag: TimeInterval { get }
    }

    public struct LiveHistoryItem: Equatable, Sendable {
        public var isUser: Bool
        public var text: String

        public init(isUser: Bool, text: String) {
            self.isUser = isUser
            self.text = text
        }
    }

    public enum GPTLive {
        public static let model = "gpt-live-1.2"
        public static let voice = "marin"
        public static let url = URL(string: "wss://api.openai.com/v1/live/sessions")!
        public static let rate = 24000.0
        public static let audioControls =
            "Mute silences the user's microphone. The phone's volume buttons control the sound of your replies."

        public static let instructions = """
            You are the voice of PocketShell, an app that controls coding agents on the user's computer. Speak English. \
            Be brief and calm: one short sentence unless the user asks for more. No filler phrases, no offers of more help.
            Answer greetings, small talk, and general questions yourself.
            Everything else belongs to the app: orders for an agent, session, tab, or the screen, answers to an agent's \
            question, and every question about agents, threads, sessions, or tabs, such as how many there are, their \
            names, their status, and what they said or did. The app sends you facts about the agents only so that you \
            know the names: do not answer from them. The app hears the user too and does these itself. Then stay silent, \
            do not acknowledge, and do not guess: the app gives you the result to say. When the user greets you and asks \
            or orders one of these in the same breath, all of it belongs to the app: do not greet back. Never say that \
            something was done, sent, opened, or closed before the app told you.
            When the app gives you a text to read, read exactly that text.
            \(audioControls)
            Interruption policy: stop at once when the user speaks to you. Do not answer while the user is still in the \
            middle of a thought.
            Backchannel policy: a rare, quiet "mm-hm" while the user tells something long, never after an order.
            """

        static func start(history: [LiveHistoryItem], facts: String?) -> [String: Any] {
            var input: [[String: Any]] = history.map { item in
                [
                    "type": "message", "role": item.isUser ? "user" : "assistant",
                    "content": [["type": item.isUser ? "input_text" : "output_text", "text": item.text]],
                ]
            }
            if let facts {
                input.append([
                    "type": "message", "role": "developer", "content": [["type": "input_text", "text": facts]],
                ])
            }
            return [
                "type": "session.start",
                "session": [
                    "model": model, "instructions": instructions, "store": false, "input": input,
                    "speech_eagerness": "high",
                    "audio": ["format": ["type": "audio/pcm", "rate": Int(rate)], "output": ["voice": voice]],
                    "delegation": ["type": "client", "acknowledgement_delay_ms": 800],
                ] as [String: Any],
            ]
        }

        static func read(_ text: String) -> String {
            let clean = text.replacingOccurrences(of: "<", with: " ").replacingOccurrences(of: ">", with: " ")
                .replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "_", with: " ")
            return "Read the following exactly, without an introduction or explanation: <say>\(clean)</say>"
        }

        /// Lowercased words, numbers spelled out: a transcript may write "tab two" for "tab 2".
        static func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.flatMap { word -> [String] in
                guard let number = Int(word) else { return [String(word)] }
                let spelled = spelling.string(from: NSNumber(value: number)) ?? String(word)
                return spelled.split { !$0.isLetter }.map(String.init)
            }.filter { !["and", "point", "dot"].contains($0) }
        }

        private static let spelling: NumberFormatter = {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.numberStyle = .spellOut
            return formatter
        }()

        /// Whether `said` is `text` and nothing else: "I am not closing Claude" is not "Closing Claude".
        static func isSame(_ said: String, as text: String) -> Bool {
            words(said).joined() == words(text).joined()
        }

        static func letters(_ text: String) -> String { words(text).joined() }

        /// The part of a cut text that was not said yet. Letters, because a transcript can split or join words, but
        /// matched from word to word: the "not" of a new sentence is not the start of "notes".
        struct CutRest {
            private let letters: Substring
            /// Where a word starts, and the end.
            private let borders: Set<Int>

            init(_ text: String, said: String) {
                let words = GPTLive.words(text)
                let all = words.joined()
                let said = GPTLive.letters(said)
                // The same text can be read again at once, so its beginning is not part of the rest.
                let skipped = all.hasPrefix(said) ? said.count : 0
                letters = all.dropFirst(skipped)
                var borders: Set<Int> = [0]
                var end = 0
                for word in words {
                    end += word.count
                    if end >= skipped { borders.insert(end - skipped) }
                }
                self.borders = borders
            }

            /// Whether `said` is somewhere in the rest. Its last word can be incomplete.
            func contains(_ said: String) -> Bool { borders.contains { letters.dropFirst($0).hasPrefix(said) } }

            /// Whether `said` is exactly the next words.
            func begins(with said: String) -> Bool { letters.hasPrefix(said) && borders.contains(said.count) }
        }

        /// The least time a voice needs to say `text`: nobody speaks 20 letters in a second.
        static func shortestSpeech(_ text: String) -> TimeInterval {
            Double(words(text).joined().count) / 20
        }

        /// How much of `text` was said, in order, and whether that includes its last word. Names such as "web|tools"
        /// are read as one word, so the words are looked up in the speech without its spaces.
        static func coverage(of text: String, in said: String) -> (share: Double, reachedEnd: Bool) {
            let wanted = words(text)
            guard !wanted.isEmpty else { return (1, true) }
            let spoken = words(said).joined()
            var from = spoken.startIndex
            var found = 0
            var last = false
            for word in wanted {
                let limit = spoken.index(from, offsetBy: word.count + 24, limitedBy: spoken.endIndex) ?? spoken.endIndex
                let match = spoken.range(of: word, range: from..<limit)
                last = match != nil
                guard let match else { continue }
                found += 1
                from = match.upperBound
            }
            return (Double(found) / Double(wanted.count), last)
        }

        /// One append holds at most 500 tokens.
        static func chunks(_ text: String, limit: Int = 900) -> [String] {
            var chunks: [String] = []
            for word in text.split(separator: " ", omittingEmptySubsequences: true) {
                guard var last = chunks.last, last.count + word.count < limit,
                    !(last.count > limit * 2 / 3 && last.last.map { ".!?".contains($0) } == true)
                else {
                    chunks.append(String(word.prefix(limit)))
                    continue
                }
                last += " " + word
                chunks[chunks.count - 1] = last
            }
            return chunks
        }
    }

    /// The microphone side: called on the audio thread, sends silence while muted so the session timeline keeps running.
    final class LiveMicrophone: @unchecked Sendable {
        private let lock = NSLock()
        private let resampler = PCM16Resampler(sampleRate: GPTLive.rate)
        private var muted = false
        private var send: (@Sendable (SocketMessage) -> Void)?
        /// What the user said while the session opened, nil when it is not kept.
        private var early: Data?
        private static let second = Int(GPTLive.rate) * 2

        func set(muted on: Bool) { lock.withLock { muted = on } }

        func keep() { lock.withLock { early = Data() } }

        func set(send: (@Sendable (SocketMessage) -> Void)?) {
            lock.withLock {
                if let send, let early {
                    for start in stride(from: 0, to: early.count, by: Self.second) {
                        send(Self.message(early[start..<min(start + Self.second, early.count)]))
                    }
                }
                early = nil
                self.send = send
            }
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            guard lock.withLock({ send != nil || early != nil }), var pcm = resampler.convert(buffer) else { return }
            lock.withLock {
                if muted { pcm = Data(count: pcm.count) }
                if let send {
                    send(Self.message(pcm))
                } else if let early, early.count < Self.second * Int(LiveVoice.startTimeout) {
                    self.early = early + pcm
                }
            }
        }

        private static func message(_ pcm: Data) -> SocketMessage {
            .text(#"{"type":"session.input_audio.append","audio":"\#(pcm.base64EncodedString())"}"#)
        }
    }

    private final class LiveOutbox: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting = 0
        let messages: AsyncStream<SocketMessage>
        private let continuation: AsyncStream<SocketMessage>.Continuation

        init() { (messages, continuation) = AsyncStream<SocketMessage>.makeStream() }

        var backlog: Int { lock.withLock { waiting } }

        func push(_ message: SocketMessage) {
            lock.withLock { waiting += 1 }
            continuation.yield(message)
        }

        func sent() { lock.withLock { waiting -= 1 } }
        func finish() { continuation.finish() }
    }

    @MainActor
    public final class LiveVoice: ProviderMouth, LiveTalker {
        public var onEvent: ((MouthEvent) -> Void)?
        public var onFailure: ((SonioxError, [Utterance], Int?) -> Void)?
        public var onDelegation: (() -> Void)?
        public var history: @MainActor () -> [LiveHistoryItem] = { [] }
        /// Removes secrets from every text that leaves the device.
        public var scrub: @MainActor (String) -> String = { $0 }
        public private(set) var isSpeaking = false
        public private(set) var lastError: String?
        /// Gaps in the sound, for the conversation log.
        public var onNotice: ((String) -> Void)?

        static let voiced: Float = 0.0046
        /// Seconds of received silence that are still played after speech.
        static let hang: TimeInterval = 0.5
        static let segmentGap: TimeInterval = 0.6
        /// Received silence that ends what was cut: a text of the app has pauses of its own, the voice's words are shorter.
        static let cutGap: TimeInterval = 0.7
        static let ownCutGap: TimeInterval = 0.4
        static let wordsWithoutSound: TimeInterval = 1.5
        /// The sound arrives in 100 ms pieces in real time, so without a cushion every late piece is a gap.
        static let firstCushion: TimeInterval = 0.2
        static let maxCushion: TimeInterval = 0.5
        static let stallTimeout: TimeInterval = 2.5
        static let stopReading =
            "Stop reading the last text now and do not continue it later. Answer the user as usual."
        static let stopTalking =
            "The app answers this. Stop talking now and say nothing about it yourself, until the user speaks again."
        nonisolated static let startTimeout: TimeInterval = 6
        static let sayTimeout: TimeInterval = 6
        static let settleTimeout: TimeInterval = 2.5
        static let restAfter: TimeInterval = 600
        static let retryAfter: TimeInterval = 20.5
        static let maxBacklog = 250

        private struct Item {
            /// Without secrets, as it is sent.
            var text: String
            /// As the app wrote it: the brain compares what was heard with its own text.
            var original: String
            var reply: Int?

            var utterance: Utterance { Utterance(original, reply: reply) }
        }

        private struct Active {
            var item: Item
            var since: TimeInterval
            var said = ""
            /// Seconds of voiced audio that the player finished.
            var played: TimeInterval = 0
        }

        /// The rest of a cut text still arrives for a while and must not be heard.
        private struct Cut {
            /// Nil for the voice's own words.
            var rest: GPTLive.CutRest?
            var gap: TimeInterval
            var words = ""
            /// Words since the last sound: they belong to what comes next.
            var fresh = ""
        }

        private enum Link { case off, connecting, ready, resting, failed }
        private var link = Link.off
        private var linkSince: TimeInterval = 0
        private let apiKey: String
        private let line: @MainActor () -> AudioLine?
        private let connect: SonioxConnect
        private let clock: @MainActor () -> TimeInterval
        private let tickInterval: Duration
        private let microphone = LiveMicrophone()
        private var socket: SonioxSocket?
        private var outbox: LiveOutbox?
        private var tasks: [Task<Void, Never>] = []
        private var ticker: Task<Void, Never>?
        private var facts: String?
        private var sharedFacts: String?
        private var queue: [Item] = []
        private var active: Active?
        private var retold: Set<String> = []
        private var reported = false
        private var streaming: (text: String, reply: Int)?
        private var segment = ""
        private var segmentOpen = false
        /// The end of `segment` that had no sound yet.
        private var soundless = ""
        private var cut: Cut?
        private var withdrawn: [String] = []
        private var lastVoiced: TimeInterval = -.infinity
        private var lastUse: TimeInterval = 0
        private var lastReceived: TimeInterval = -.infinity
        /// Seconds of silence received since the last voiced sound. Unlike the clock it does not count a late piece.
        private(set) var silence: TimeInterval = .infinity
        private var playing = 0
        private var voicedPlaying = 0
        private var generation = 0
        private var playEnd: TimeInterval = -.infinity
        private var inRun = false
        private var cushion = LiveVoice.firstCushion
        private var gaps: (count: Int, seconds: TimeInterval) = (0, 0)

        public init(
            apiKey: String, connect: @escaping SonioxConnect = WebSocketConnection.connect,
            tickInterval: Duration = .milliseconds(50),
            clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
            line: @escaping @MainActor () -> AudioLine?
        ) {
            self.apiKey = apiKey
            self.connect = connect
            self.tickInterval = tickInterval
            self.clock = clock
            self.line = line
        }

        public var isLive: Bool { link == .ready }
        public private(set) var lag: TimeInterval = 0
        public var isYielding = false {
            didSet {
                guard isYielding, !oldValue, active == nil, segmentOpen else { return }
                cutOwnWords()
            }
        }

        public var report: String { "\(link)\(lastError.map { " error=\($0)" } ?? "")" }

        public var sink: @Sendable (AVAudioPCMBuffer) -> Void {
            let microphone = microphone
            return { microphone.append($0) }
        }

        public func start() {
            guard ticker == nil else { return }
            open()
            let tickInterval = tickInterval
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    self?.tick()
                    try? await Task.sleep(for: tickInterval)
                }
            }
        }

        public func shutdown() {
            ticker?.cancel()
            ticker = nil
            close(to: .off)
            queue = []
            active = nil
            streaming = nil
            stopPlayback()
            isSpeaking = false
        }

        public func setMuted(_ on: Bool) { microphone.set(muted: on) }

        public func wake() {
            lastUse = clock()
            if link == .resting { open() }
        }

        public func share(_ facts: String) {
            let facts = scrub(facts)
            guard facts != self.facts else { return }
            self.facts = facts
            sendFacts()
        }

        private func sendFacts() {
            guard link == .ready, let facts, facts != sharedFacts else { return }
            sharedFacts = facts
            send("session.thinking.append", content: facts)
        }

        public func chime() {
            guard let tone = Self.tone else { return }
            _ = line()?.schedule(tone) {}
        }

        public func speak(_ text: String) {
            finish()
            enqueue(text, reply: nil)
        }

        public func stream(_ delta: String, reply: Int) {
            if let open = streaming, open.reply != reply { finish() }
            streaming = ((streaming?.text ?? "") + delta, reply)
        }

        public func finish() {
            guard let done = streaming else { return }
            streaming = nil
            enqueue(done.text, reply: done.reply)
        }

        public func stop() {
            queue = []
            streaming = nil
            let silent = segment.isEmpty && active?.said.isEmpty != false && active?.played == 0
            if segmentOpen || playing > 0 {
                startCut(silent ? nil : active?.item.text, said: (active?.said ?? "") + segment)
                if active != nil, !silent { send("session.instructions.append", content: Self.stopReading) }
            }
            reportSpoken()
            reported = false
            segment = ""
            soundless = ""
            segmentOpen = false
            if let active, silent {
                withdrawn.append(active.item.text)
                send("session.instructions.append", content: "The user spoke first. Do not read the last text anymore.")
            }
            active = nil
            stopPlayback()
            settle()
        }

        public func reportSpoken() {
            guard !reported else { return }
            reported = true
            var said = ((active?.said ?? "") + " " + segment).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let active, let reply = active.item.reply else {
                if let active, voicedPlaying == 0, silence > 0, wasSpoken(active, said: said) {
                    // A quick answer comes before the quiet that ends the text.
                    lag = max(0, clock() - lastVoiced)
                    onEvent?(.heard(active.item.original + " ", reply: nil))
                    lag = 0
                } else if !said.isEmpty {
                    onEvent?(.said(said + "…"))
                }
                return
            }
            if said.isEmpty, active.played > 0 || segmentOpen {
                // The sound is ahead of its transcript.
                said = active.item.text.split(separator: " ").prefix(2).joined(separator: " ")
            }
            guard !said.isEmpty else { return }
            onEvent?(Self.isStart(said, of: active.item.text) ? .heard(said, reply: reply) : .said(said + "…"))
        }

        private static func isStart(_ said: String, of text: String) -> Bool {
            let spoken = GPTLive.words(said)
            return GPTLive.coverage(of: said, in: text).share >= 0.8 && spoken.count <= GPTLive.words(text).count + 2
        }

        private static func begins(_ said: String, _ text: String) -> Bool {
            let spoken = GPTLive.words(said)
            let words = GPTLive.words(text)
            return spoken.count >= min(2, words.count) && words.starts(with: spoken.prefix(2))
        }

        private func enqueue(_ text: String, reply: Int?) {
            let original = SpeechChunker.clean(text)
            let chunks = GPTLive.chunks(scrub(original)).filter { !GPTLive.words($0).isEmpty }
            guard !chunks.isEmpty else { return }
            queue += chunks.map {
                Item(text: $0, original: chunks.count == 1 ? original : $0, reply: reply)
            }
            wake()
            sayNext()
            settle()
        }

        private func sayNext() {
            // Its own words must be over: their sound would count as the sound of the text.
            guard link == .ready, active == nil, !segmentOpen, !queue.isEmpty, !ownWordsArrive else { return }
            let item = queue.removeFirst()
            active = Active(item: item, since: clock())
            reported = false
            withdrawn.removeAll { Self.begins($0, item.text) }
            send("session.instructions.append", content: GPTLive.read(item.text))
        }

        /// The server sends each word up to 0.3 s before its sound, so words without sound announce more of it.
        private var ownWordsArrive: Bool {
            guard let cut, cut.rest == nil else { return false }
            return silence < (cut.fresh.isEmpty ? cut.gap : Self.wordsWithoutSound)
                && clock() - lastReceived <= Self.stallTimeout
        }

        /// The app answers and has no text to read yet, so everything that arrives is the voice's own.
        private var dropsOwnWords: Bool { isYielding && active == nil }

        private func cutOwnWords() {
            let said = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            startCut(nil, said: "")
            cut?.gap = Self.segmentGap
            cut?.fresh = soundless
            send("session.instructions.append", content: Self.stopTalking)
            segment = ""
            soundless = ""
            guard segmentOpen else { return }
            segmentOpen = false
            stopPlayback()
            if !said.isEmpty { onEvent?(.said(said + "…")) }
            settle()
        }

        private func settle() {
            let speaking = segmentOpen || playing > 0 || active != nil || !queue.isEmpty
            guard speaking != isSpeaking else { return }
            isSpeaking = speaking
            if !speaking { onEvent?(.level(0)) }
            onEvent?(speaking ? .started : .idle)
        }

        private func tick() {
            let now = clock()
            switch link {
            case .connecting where now - linkSince > Self.startTimeout:
                fail(.init(.timeout, message: "No answer from OpenAI", service: "OpenAI"))
            case .failed where now - linkSince > Self.retryAfter:
                open()
            case .ready:
                if let outbox, outbox.backlog > Self.maxBacklog {
                    fail(.init(.timeout, message: "The connection is too slow", service: "OpenAI"))
                    return
                }
                closeSegmentIfQuiet(now)
                if isSpeaking { lastUse = now }
                if now - lastUse > Self.restAfter { close(to: .resting) }
            default:
                break
            }
        }

        private func closeSegmentIfQuiet(_ now: TimeInterval) {
            let quiet = voicedPlaying == 0 ? now - lastVoiced : 0
            // No sound at all is a stalled connection, not the end of the words.
            let ended = silence >= Self.hang || now - lastReceived > Self.stallTimeout
            if segmentOpen, quiet > Self.segmentGap, ended {
                segmentOpen = false
                noteGaps()
                // Own words without their sound belong to the next sentence: a lost "not" would make it the text.
                let next = active == nil ? soundless : ""
                let said = segment.dropLast(next.count).trimmingCharacters(in: .whitespacesAndNewlines)
                segment = next
                if active != nil {
                    active?.said += " " + said
                } else if !said.isEmpty {
                    onEvent?(.said(said))
                }
            }
            if active == nil { sayNext() }
            lag = quiet
            if let current = active, !segmentOpen { judge(current, quiet: quiet, now: now) }
            settle()
            lag = 0
        }

        private func judge(_ current: Active, quiet: TimeInterval, now: TimeInterval) {
            let covered = GPTLive.coverage(of: current.item.text, in: current.said)
            let close =
                covered.share >= 0.85 && covered.reachedEnd
                && current.played >= GPTLive.shortestSpeech(current.item.text)
            if current.item.reply == nil ? wasSpoken(current, said: current.said) : close {
                active = nil
                retold.remove(current.item.text)
                onEvent?(.heard(current.item.original + " ", reply: current.item.reply))
                sayNext()
            } else if covered.share >= 0.3, quiet > Self.settleTimeout {
                if let reply = current.item.reply {
                    active = nil
                    onEvent?(.heard(current.said + " ", reply: reply))
                } else if retold.insert(current.item.text).inserted {
                    // Other words are never reported as heard: an action may wait for the text. The brain says a text
                    // with an action again; only a text that stopped part way is always read again.
                    active = nil
                    if !close { queue.insert(current.item, at: 0) }
                    onEvent?(.said(current.said.trimmingCharacters(in: .whitespacesAndNewlines)))
                } else {
                    retold.remove(current.item.text)
                    fail(.init(.timeout, message: "The text was not spoken in full", service: "OpenAI"))
                    return
                }
                sayNext()
            } else if now - max(current.since, lastVoiced) > Self.sayTimeout {
                let said = current.said.trimmingCharacters(in: .whitespacesAndNewlines)
                if !said.isEmpty { onEvent?(.said(said)) }
                fail(.init(.timeout, message: "The text was not spoken", service: "OpenAI"))
            }
        }

        private func wasSpoken(_ text: Active, said: String) -> Bool {
            GPTLive.isSame(said, as: text.item.text) && text.played >= GPTLive.shortestSpeech(text.item.text)
        }

        private func open() {
            guard link != .connecting, link != .ready else { return }
            // After a lost connection the brain answered what was said meanwhile.
            if link != .failed { microphone.keep() }
            link = .connecting
            linkSince = clock()
            lastUse = linkSince
            let socket = connect(GPTLive.url, apiKey)
            let outbox = LiveOutbox()
            self.socket = socket
            self.outbox = outbox
            tasks = [
                Task.detached {
                    for await message in outbox.messages {
                        do { try await socket.send(message) } catch { return }
                        outbox.sent()
                    }
                },
                Task { [weak self] in
                    while !Task.isCancelled {
                        do {
                            let message = try await socket.receive()
                            guard let self, self.socket === socket else { return }
                            self.receive(message)
                        } catch {
                            guard let self, !Task.isCancelled, self.socket === socket else { return }
                            self.dropped(error)
                            return
                        }
                    }
                },
            ]
            sharedFacts = facts
            let earlier = history().map { LiveHistoryItem(isUser: $0.isUser, text: scrub($0.text)) }
            outbox.push(.text(SonioxJSON.string(GPTLive.start(history: earlier, facts: facts))))
        }

        private func close(to next: Link) {
            if link == .ready { outbox?.push(.text(#"{"type":"session.close"}"#)) }
            link = next
            linkSince = clock()
            microphone.set(send: nil)
            outbox?.finish()
            outbox = nil
            let closing = socket
            socket = nil
            for task in tasks.dropFirst() { task.cancel() }
            let sender = tasks.first
            tasks = []
            guard let closing else { return }
            Task.detached {
                // The close message ends the paid session; give it a moment before the socket goes away.
                try? await Task.sleep(for: .seconds(1))
                sender?.cancel()
                closing.close()
            }
        }

        private func dropped(_ error: Error) {
            let code = (error as? URLError)?.code
            let rejected = link == .connecting && code == .badServerResponse
            fail(
                rejected
                    ? .init(.auth, message: "The API key was rejected", service: "OpenAI")
                    : .init(.network, message: error.localizedDescription, service: "OpenAI"))
        }

        private func fail(_ error: SonioxError) {
            lastError = error.message
            var unspoken = queue.map(\.utterance)
            if let active { unspoken.insert(active.item.utterance, at: 0) }
            let open = streaming?.reply
            if let streaming { unspoken.append(Utterance(streaming.text, reply: streaming.reply)) }
            queue = []
            active = nil
            streaming = nil
            segment = ""
            soundless = ""
            segmentOpen = false
            cut = nil
            withdrawn = []
            close(to: error.kind == .auth ? .off : .failed)
            stopPlayback()
            let spoke = isSpeaking
            isSpeaking = false
            onFailure?(error, unspoken, open)
            if spoke { onEvent?(.idle) }
        }

        private func send(_ type: String, content: String) {
            outbox?.push(
                .text(SonioxJSON.string(["type": type, "delegation_id": NSNull(), "content": content])))
        }

        private func receive(_ message: SocketMessage) {
            guard let event = SonioxJSON.object(message), let type = event["type"] as? String else { return }
            switch type {
            case "session.started":
                guard link == .connecting, let outbox else { return }
                onNotice?(String(format: "live voice ready after %.1f s", clock() - linkSince))
                link = .ready
                linkSince = clock()
                lastError = nil
                microphone.set(send: { outbox.push($0) })
                sendFacts()
                sayNext()
            case "session.output_audio.delta":
                if let text = event["delta"] as? String, let data = Data(base64Encoded: text) { play(data) }
            case "session.output_transcript.delta":
                guard var delta = event["delta"] as? String, !delta.isEmpty else { return }
                if dropsOwnWords, cut == nil { cutOwnWords() }
                if let cut {
                    guard let new = newWords(after: cut, delta) else { return }
                    self.cut = nil
                    delta = new
                }
                segment += delta
                soundless += delta
                if let index = withdrawn.firstIndex(where: { Self.begins(segment, $0) }) {
                    startCut(withdrawn.remove(at: index), said: segment)
                    segment = ""
                    soundless = ""
                    segmentOpen = false
                    stopPlayback()
                    settle()
                    return
                }
                onEvent?(.saying(delta))
            case "session.delegation.created":
                if let id = (event["delegation"] as? [String: Any])?["id"] as? String {
                    // Any append on the delegation cancels the automatic "let me check".
                    outbox?.push(
                        .text(
                            SonioxJSON.string([
                                "type": "session.thinking.append", "delegation_id": id,
                                "content":
                                    "The app is on it and gives you the result to say. Say nothing about it now.",
                            ])))
                }
                onDelegation?()
            case "session.closed":
                let reason = event["reason"] as? String
                if reason == "expired" {
                    close(to: .resting)
                    open()
                } else {
                    fail(.init(.server, message: "Session closed: \(reason ?? "?")", service: "OpenAI"))
                }
            case "error":
                let error = event["error"] as? [String: Any]
                lastError = error?["message"] as? String ?? "Unknown error"
                if link == .connecting {
                    fail(.init(.server, message: lastError ?? "", service: "OpenAI"))
                }
            default:
                break
            }
        }

        private func startCut(_ text: String?, said: String) {
            cut = Cut(rest: text.map { .init($0, said: said) }, gap: text == nil ? Self.ownCutGap : Self.cutGap)
        }

        /// The words after a cut that are not the cut text anymore, nil while they still are.
        private func newWords(after cut: Cut, _ delta: String) -> String? {
            if silence >= cut.gap, !dropsOwnWords { return cut.fresh + delta }
            let words = cut.words + delta
            self.cut?.words = words
            self.cut?.fresh += delta
            guard let rest = cut.rest, !rest.contains(GPTLive.letters(words)) else { return nil }
            // The new text can follow without a pause. Only the next words of the cut text may be left out before it:
            // any other word, such as a "not", must stay, or the text would count as heard.
            let spoken = words.split(separator: " ")
            let start = active.flatMap { next in
                spoken.indices.first {
                    rest.begins(with: GPTLive.letters(spoken[..<$0].joined(separator: " ")))
                        && GPTLive.letters(next.item.text)
                            .hasPrefix(GPTLive.letters(spoken[$0...].joined(separator: " ")))
                }
            }
            return spoken[(start ?? 0)...].joined(separator: " ")
        }

        private func play(_ data: Data) {
            guard let buffer = PCM.floatBuffer(s16le: data, sampleRate: GPTLive.rate) else { return }
            let now = clock()
            let voiced = PCM.level(buffer) / 5 > Self.voiced
            let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
            let before = silence
            lastReceived = now
            silence = voiced ? 0 : silence + seconds
            if voiced, dropsOwnWords, cut == nil { cutOwnWords() }
            if let cut {
                guard voiced else { return }
                guard before >= cut.gap, !dropsOwnWords else {
                    self.cut?.fresh = ""
                    // The next text waits for its turn: its time to begin starts after the old one.
                    lastVoiced = now
                    return
                }
                self.cut = nil
                segment = cut.fresh
                if !segment.isEmpty { onEvent?(.saying(segment)) }
            }
            if voiced {
                lastVoiced = now
                segmentOpen = true
                soundless = ""
            } else if before >= Self.hang {
                inRun = false
                return
            }
            schedule(buffer, seconds: seconds, voiced: voiced, now: now)
            settle()
            if voiced { onEvent?(.level(PCM.level(buffer))) }
        }

        private func schedule(_ buffer: AVAudioPCMBuffer, seconds: TimeInterval, voiced: Bool, now: TimeInterval) {
            var lead: TimeInterval = 0
            if now >= playEnd {
                if inRun {
                    let late = now - playEnd
                    gaps = (gaps.count + 1, gaps.seconds + late)
                    cushion = min(Self.maxCushion, cushion + max(0.1, late))
                }
                lead = cushion
            }
            let generation = generation
            playing += 1
            if voiced { voicedPlaying += 1 }
            let sound = lead > 0 ? PCM.delayed(buffer, by: lead) ?? buffer : buffer
            let scheduled =
                line()?.schedule(sound) { [weak self] in
                    Task { @MainActor in self?.played(generation, seconds: seconds, voiced: voiced) }
                } ?? false
            inRun = scheduled
            if scheduled {
                playEnd = max(now, playEnd) + lead + seconds
            } else {
                played(generation, seconds: 0, voiced: voiced)
            }
        }

        private func played(_ value: Int, seconds: TimeInterval, voiced: Bool) {
            guard value == generation else { return }
            playing = max(0, playing - 1)
            guard voiced else { return }
            voicedPlaying = max(0, voicedPlaying - 1)
            lastVoiced = clock()
            active?.played += seconds
        }

        private func noteGaps() {
            guard gaps.count > 0 else { return }
            onNotice?(
                String(
                    format: "live voice sound: %d gaps, %.2f s, cushion now %.2f s", gaps.count, gaps.seconds, cushion))
            gaps = (0, 0)
        }

        private func stopPlayback() {
            generation += 1
            playing = 0
            voicedPlaying = 0
            playEnd = -.infinity
            inRun = false
            noteGaps()
            line()?.stop()
        }

        private static let tone: AVAudioPCMBuffer? = {
            let frames = Int(GPTLive.rate * 0.16)
            let samples = (0..<frames).map { index -> Int16 in
                let time = Double(index) / GPTLive.rate
                let pitch = time < 0.07 ? 660.0 : 880.0
                let envelope = min(1, time / 0.008) * min(1, (0.16 - time) / 0.05)
                return Int16(sin(2 * .pi * pitch * time) * envelope * 4200)
            }
            let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
            return PCM.floatBuffer(s16le: data, sampleRate: GPTLive.rate)
        }()
    }
#endif
