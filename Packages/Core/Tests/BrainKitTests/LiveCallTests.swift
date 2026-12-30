#if os(macOS)
    @preconcurrency import AVFoundation
    import Foundation
    import Testing
    import VoiceKit

    @testable import BrainKit

    /// A real call through GPT-Live, the worker model and on-device speech recognition. Opt-in, because it bills:
    /// PS_LIVE_VOICE_KEY (OpenAI), PS_LIVE_BRAIN_URL, PS_LIVE_BRAIN_KEY, PS_LIVE_BRAIN_MODEL.
    private let environment = ProcessInfo.processInfo.environment

    private final class ClockLine: AudioLine, @unchecked Sendable {
        private let lock = NSLock()
        private var end: TimeInterval = 0
        private var generation = 0

        func schedule(_ buffer: AVAudioPCMBuffer, completion: @escaping @Sendable () -> Void) -> Bool {
            let now = ProcessInfo.processInfo.systemUptime
            let (delay, current) = lock.withLock { () -> (TimeInterval, Int) in
                end = max(end, now) + Double(buffer.frameLength) / buffer.format.sampleRate
                return (end - now, generation)
            }
            Task.detached {
                try? await Task.sleep(for: .seconds(delay))
                if self.lock.withLock({ self.generation == current }) { completion() }
            }
            return true
        }

        func stop() {
            lock.withLock {
                generation += 1
                end = 0
            }
        }
    }

    /// The iPhone's ears without the microphone: the same recognizer, quiet watch and phrase repair.
    @available(macOS 26, *)
    @MainActor
    private final class StreamEars: VoiceEars {
        var onEvent: ((EarsEvent) -> Void)?
        var muted = false
        private var stream: SpeechStream?
        private var task: Task<Void, Never>?
        private let quiet = QuietWatch(after: 0.5)

        func start() async throws {
            let stream = try await SpeechStream.make(contextualStrings: ["Claude", "Codex", "tmux"])
            self.stream = stream
            task = Task { [weak self, quiet] in
                var repair = PhraseRepair(watch: quiet)
                do {
                    for try await event in stream.events { self?.onEvent?(repair.event(event)) }
                } catch {}
            }
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            guard let stream else { return }
            stream.append(buffer)
            if quiet.append(buffer) { Task { await stream.flush() } }
        }

        func stop() { task?.cancel() }
    }

    private func recorded(_ text: String) throws -> [Float] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-r", "185", "-o", file.path, "--data-format=LEF32@24000", text]
        try say.run()
        while say.isRunning { usleep(20_000) }
        let audio = try AVAudioFile(forReading: file)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let first = samples.firstIndex { abs($0) > 0.01 } ?? 0
        return Array(samples[first...(samples.lastIndex { abs($0) > 0.01 } ?? first)])
    }

    @available(macOS 26, *)
    @MainActor
    private final class Call {
        let ears = StreamEars()
        let line = ClockLine()
        let voice: LiveVoice
        let brain: VoiceBrain
        let began = ProcessInfo.processInfo.systemUptime
        var commands: [(at: TimeInterval, text: String)] = []
        var voiceLines: [(at: TimeInterval, text: String)] = []
        private var pending: [Float] = []
        private var pump: Task<Void, Never>?
        private var watch: Task<Void, Never>?

        init(openAIKey: String, model: OpenAIChatClient) throws {
            let list = try fixture("list-agents.txt")
            let line = line
            voice = LiveVoice(apiKey: openAIKey) { line }
            let commands = Commands()
            let toolbox = AgentToolbox(
                io: .init(
                    exec: { command in
                        commands.add(command)
                        return command.contains("list-panes") ? list : ""
                    },
                    focus: { _ in true },
                    current: { CurrentTarget(tmuxSession: "work", windowIndex: 2, windowID: "@7") },
                    sleep: { _ in }))
            let live = voice
            brain = VoiceBrain(
                hostID: "host-1", hostName: "devbox", ears: ears, mouth: voice, model: model, toolbox: toolbox,
                audio: .init(start: { live.start() }, stop: { live.shutdown() }), pollInterval: .seconds(60))
            brain.live = voice
            commands.onAdd = { [weak self] text in self?.commands.append((self?.now ?? 0, text)) }
        }

        var now: TimeInterval { ProcessInfo.processInfo.systemUptime - began }

        func start(waits: Bool = true) async {
            await brain.start()
            let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
            let sink = voice.sink
            pump = Task { @MainActor [weak self] in
                let start = ContinuousClock.now
                var frame = 0
                while !Task.isCancelled, let self {
                    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
                    buffer.frameLength = 480
                    for index in 0..<480 {
                        buffer.floatChannelData![0][index] =
                            (index < self.pending.count ? self.pending[index] * 0.6 : 0)
                            + Float.random(in: -0.0008...0.0008)
                    }
                    self.pending.removeFirst(min(480, self.pending.count))
                    sink(buffer)
                    self.ears.append(buffer)
                    frame += 1
                    try? await Task.sleep(until: start + .milliseconds(20 * frame))
                }
            }
            if waits { _ = await eventually(.seconds(8)) { self.voice.isLive } }
        }

        func user(_ text: String) async throws -> TimeInterval {
            pending = try await Task.detached { try recorded(text) }.value
            _ = await eventually(.seconds(12)) { self.pending.isEmpty }
            return now
        }

        func settle(_ quiet: TimeInterval = 2.5) async {
            var since = now
            let limit = now + 16
            while now < limit, now - since < quiet {
                if voice.isSpeaking || brain.phase != .listening { since = now }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }

        func end() {
            pump?.cancel()
            brain.end()
        }

        final class Commands {
            var onAdd: (@MainActor (String) -> Void)?
            @MainActor func add(_ text: String) { onAdd?(text) }
        }
    }

    @available(macOS 26, *)
    @MainActor
    @Test(.enabled(if: environment["PS_LIVE_VOICE_KEY"] != nil), .timeLimit(.minutes(4)))
    func aRealCallDoesWhatWasOrderedAndNothingElse() async throws {
        let base = try #require(environment["PS_LIVE_BRAIN_URL"].flatMap(URL.init(string:)))
        var model = OpenAIChatClient(
            baseURL: base, apiKey: environment["PS_LIVE_BRAIN_KEY"] ?? "",
            model: environment["PS_LIVE_BRAIN_MODEL"] ?? "claude-sonnet-5-6")
        model.effort = "none"
        let call = try Call(openAIKey: environment["PS_LIVE_VOICE_KEY"] ?? "", model: model)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-call-\(UUID().uuidString)")
        let store = ConversationLogStore(directory: directory)
        let log = ConversationLog(store: store, hostID: "host-1", secrets: [])
        call.brain.log = log
        await call.start()
        #expect(call.voice.isLive)
        func sends(after time: TimeInterval) -> [(at: TimeInterval, text: String)] {
            call.commands.filter {
                $0.at > time
                    && ["send-keys", "paste-buffer", "set-buffer", "load-buffer", "kill-window"].contains(
                        where: $0.text.contains)
            }
        }
        await call.settle(1)
        var acted: [String] = []
        for (text, wanted) in [
            ("How many agents are there?", false), ("Tell Claude in api to run the tests again.", true),
            ("Don't close the codex session yet.", false), ("What is seven times eight?", false),
            ("What did Claude in api say last?", false), ("Close the codex session in web.", true),
        ] {
            let end = try await call.user(text)
            await call.settle(text.hasPrefix("Close") ? 5 : 2.5)
            let done = sends(after: end - 0.3)
            acted.append("\(text) acted=\(done.first.map { String(format: "%.2f s", $0.at - end) } ?? "no")")
            #expect(done.isEmpty != wanted, "\(text): \(done.map(\.text.count))")
        }
        let thought = try await call.user("Tell Claude in api that the build is broken, and")
        try? await Task.sleep(for: .milliseconds(800))
        _ = try await call.user("that it must fix the header first.")
        await call.settle(5)
        #expect(Set(sends(after: thought - 1).map(\.text)).count == 1, "one thought is one message")
        let end = try await call.user("Interrupt Claude in api.")
        _ = await eventually(.seconds(9)) { call.brain.pendingConfirmation != nil && !call.voice.isSpeaking }
        _ = try await call.user("No, stop.")
        await call.settle(4)
        #expect(sends(after: end).isEmpty, "stopped in the window")
        call.end()
        log.close()
        log.drain()
        print(acted.joined(separator: "\n"))
        if let file = log.fileURL as URL?, let text = try? String(contentsOf: file, encoding: .utf8) {
            for line in text.split(separator: "\n") where !line.contains("\"mouth\"") {
                print("LOG", line.prefix(330))
            }
        }
        try? FileManager.default.removeItem(at: directory)
    }

    @available(macOS 26, *)
    @MainActor
    @Test(.enabled(if: environment["PS_LIVE_VOICE_KEY"] != nil), .timeLimit(.minutes(4)))
    func aRealCallAnswersAQuestionFromTheFirstSecond() async throws {
        let base = try #require(environment["PS_LIVE_BRAIN_URL"].flatMap(URL.init(string:)))
        var model = OpenAIChatClient(
            baseURL: base, apiKey: environment["PS_LIVE_BRAIN_KEY"] ?? "",
            model: environment["PS_LIVE_BRAIN_MODEL"] ?? "claude-sonnet-5-6")
        model.effort = "none"
        let call = try Call(openAIKey: environment["PS_LIVE_VOICE_KEY"] ?? "", model: model)
        call.voice.onNotice = { print("NOTICE", $0) }
        call.voice.onFailure = { error, _, _ in print("NOTICE failed: \(error)") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-call-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = ConversationLog(store: ConversationLogStore(directory: directory), hostID: "host-1", secrets: [])
        call.brain.log = log
        await call.start(waits: false)
        for text in [
            "Hey, how many agents are open?", "Good morning.", "Hi there, which agents are waiting for me?",
            "What is the capital of France?", "How many tabs do I have?",
        ] {
            _ = try await call.user(text)
            await call.settle(4)
        }
        call.end()
        log.close()
        log.drain()
        for line in try String(contentsOf: log.fileURL, encoding: .utf8).split(separator: "\n") {
            print("LOG", line.prefix(400))
        }
    }
#endif
