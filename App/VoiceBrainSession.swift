import BrainKit
import Foundation
import KeyKit
import Models
import SSHKit
import VoiceKit

#if os(iOS)
    import AVFoundation
#endif

enum BrainSettings {
    static let baseURLKey = "pocketshell.brainBaseURL"
    static let modelKey = "pocketshell.brainModel"
    static let voiceKey = "pocketshell.brainVoice"
    static let apiKeyAccount = "pocketshell.brain.apiKey"
    static let defaultModel = "claude-opus-5-5"
    static let earsKey = "pocketshell.speechEars"
    static let mouthKey = "pocketshell.speechMouth"
    static let sonioxVoiceKey = "pocketshell.sonioxVoice"
    static let turnEndKey = "pocketshell.speechTurnEnd"
    static let readRepliesKey = "pocketshell.brainReadReplies"
    static let sonioxKeyAccount = "pocketshell.soniox.apiKey"
    static let saveAudioKey = "pocketshell.benchmarkSaveAudio"
    static let logsKey = "pocketshell.voiceLogs"
    static let liveVoiceKey = "pocketshell.liveVoice"
    static let openAIKeyAccount = "pocketshell.openai.apiKey"

    static var isUITest: Bool { ProcessInfo.processInfo.environment["PS_UI_TEST"] == "1" }

    private static var voiceDataRoot: URL {
        guard isUITest, let name = ProcessInfo.processInfo.environment["PS_UI_TEST_VOICE_DATA"] else {
            return URL.applicationSupportDirectory
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    static var benchmarkDirectory: URL {
        voiceDataRoot.appendingPathComponent("VoiceBenchmark")
    }

    static var benchmarkLog: BenchmarkLog { BenchmarkLog(directory: benchmarkDirectory) }

    static var audioArchive: TurnAudioArchive {
        TurnAudioArchive(directory: benchmarkDirectory.appendingPathComponent("audio"))
    }

    @MainActor static let unsentMessages = UnsentMessages(
        file: voiceDataRoot.appendingPathComponent("VoiceBrain/unsent.json"))

    static var logsEnabled: Bool { UserDefaults.standard.string(forKey: logsKey) != "off" }

    static var logStore: ConversationLogStore {
        ConversationLogStore(directory: voiceDataRoot.appendingPathComponent("VoiceLogs"))
    }

    static func sessionInfo(host: HostConfig, providers: BenchmarkProviders) -> ConversationSessionInfo {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var machine = utsname()
        uname(&machine)
        let model = withUnsafeBytes(of: &machine.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let defaults = UserDefaults.standard
        let endpoint = connection?.url
        return ConversationSessionInfo(
            build: "\(version) (\(build))", device: model,
            system: ProcessInfo.processInfo.operatingSystemVersionString, host: host.name,
            hostID: host.id.uuidString, providers: providers,
            settings: [
                "endpoint": endpoint.map { "\($0.scheme ?? "")://\($0.host ?? "")" } ?? "",
                "turn_end": turnEnd.rawValue,
                "ears_setting": defaults.string(forKey: earsKey) ?? "",
                "mouth_setting": defaults.string(forKey: mouthKey) ?? "",
                "system_voice": defaults.string(forKey: voiceKey) ?? "",
                "save_audio": defaults.bool(forKey: saveAudioKey) ? "on" : "off",
                "read_replies": readsReplies ? "on" : "off",
                "ui_test": isUITest ? "1" : "0",
            ])
    }

    static var secrets: [String] {
        [connection?.key, sonioxKey, openAIKey, PasswordVault.get(account: apiKeyAccount)].compactMap { $0 }
    }

    static var sonioxKey: String? {
        PasswordVault.get(account: sonioxKeyAccount).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var openAIKey: String? {
        PasswordVault.get(account: openAIKeyAccount).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var liveKey: String? {
        guard !isUITest, UserDefaults.standard.string(forKey: liveVoiceKey) == "on" else { return nil }
        return openAIKey
    }

    static var sonioxVoice: String {
        let voice = UserDefaults.standard.string(forKey: sonioxVoiceKey) ?? ""
        return voice.isEmpty ? SonioxTTS.defaultVoice : voice
    }

    static var turnEnd: TurnEnd {
        UserDefaults.standard.string(forKey: turnEndKey).flatMap(TurnEnd.init(rawValue:)) ?? .balanced
    }

    static var readsReplies: Bool { readsReplies(UserDefaults.standard.string(forKey: readRepliesKey)) }

    static func readsReplies(_ raw: String?) -> Bool { raw != "off" }

    static func selection() -> SpeechSelection {
        let defaults = UserDefaults.standard
        return SpeechSelection.resolve(
            ears: defaults.string(forKey: earsKey), mouth: defaults.string(forKey: mouthKey),
            hasSonioxKey: sonioxKey != nil)
    }

    static var modelName: String { model(UserDefaults.standard.string(forKey: modelKey)) }

    static func client() -> BrainModel? {
        var client: OpenAIChatClient? = client(model: isUITest ? defaultModel : modelName)
        if liveKey != nil { client?.effort = "none" }
        return client
    }

    static func providers(_ selection: SpeechSelection) -> BenchmarkProviders {
        if liveKey != nil {
            return BenchmarkProviders(ears: "iphone", mouth: "openai:\(GPTLive.model)", model: modelName)
        }
        return BenchmarkProviders(
            ears: selection.ears == .soniox ? "soniox:\(SonioxSTT.model)" : "iphone",
            mouth: selection.mouth == .soniox ? "soniox:\(SonioxTTS.model):\(sonioxVoice)" : "iphone",
            model: modelName)
    }
}

@MainActor
final class VoiceBrainSession: ObservableObject {
    @Published private(set) var brain: VoiceBrain?
    @Published var expanded = false
    private(set) var testEars: TextEars?
    private var audio: AnyObject?
    private var report_: () -> String = { "-" }
    private var mirror: ConversationLogMirror?
    #if !targetEnvironment(macCatalyst)
        private let activity = VoiceActivityController()
    #endif

    static let execDeadline = 20.0

    static func bounded(
        _ exec: @escaping @MainActor (String) async -> String?, seconds: Double = execDeadline
    ) -> @MainActor (String) async -> String? {
        { command in try? await withDeadline(seconds: seconds) { await exec(command) } }
    }

    var isOn: Bool { brain?.isOn == true }

    var report: String {
        guard let brain else { return "never started" }
        let timing = brain.lastTiming.map { " last=\($0.summary)" } ?? ""
        return "mode=\(brain.mode) phase=\(brain.phase) muted=\(brain.muted) providers=\(brain.providers.ears),"
            + "\(brain.providers.mouth) audio=\(report_())\(timing)"
    }

    static func send(_ message: UnsentMessage, io: AgentToolbox.IO) async -> String? {
        var io = io
        io.exec = bounded(io.exec)
        let failure = await AgentToolbox(io: io).send(message)
        if failure == nil { BrainSettings.unsentMessages.remove(message.id) }
        return failure
    }

    func start(
        host: HostConfig, io: AgentToolbox.IO, sessions: SessionToolbox.IO? = nil,
        onDictation: @escaping (String) -> Void
    ) {
        guard !isOn else { return }
        var io = io
        let exec = Self.bounded(io.exec)
        io.exec = exec
        io.machines = { await exec($0) }
        let toolbox = AgentToolbox(io: io)
        if var sessions {
            sessions.exec = exec
            toolbox.sessions = SessionToolbox(io: sessions)
        }
        io.unsentPrompt = { agent in
            await exec(AgentControl.boxCommand(agent)).flatMap(AgentControl.unsentPrompt(fromBox:))
        }
        let selection =
            BrainSettings.isUITest ? SpeechSelection(ears: .iphone, mouth: .iphone) : BrainSettings.selection()
        let parts: Parts
        if BrainSettings.isUITest {
            let text = TextEars()
            testEars = text
            parts = Parts(ears: text, mouth: TimedMouth(), lifecycle: .none)
        } else {
            guard let made = makeLiveParts(selection) else { return }
            parts = made
        }
        let directory = URL.applicationSupportDirectory.appendingPathComponent("VoiceBrain")
        let brain = VoiceBrain(
            hostID: host.id.uuidString, hostName: host.name, ears: parts.ears, mouth: parts.mouth,
            model: BrainSettings.client(),
            toolbox: toolbox, store: ConversationStore(directory: directory), audio: parts.lifecycle,
            inputMute: BrainSettings.isUITest ? nil : InputMute())
        if let live = parts.live {
            let secrets = BrainSettings.secrets
            live.scrub = { LogScrubber.scrub($0, secrets: secrets) }
            live.history = { [weak brain] in brain?.liveHistory ?? [] }
            brain.live = live
            live.onNotice = { [weak brain] in brain?.record(.notice($0)) }
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
            (audio as? DuplexAudio)?.onRestart = { [weak brain] in brain?.record(.notice("audio engine restarted")) }
        #endif
        let providers = BrainSettings.providers(selection)
        brain.providers = providers
        brain.unsent = BrainSettings.unsentMessages
        brain.readsReplies = BrainSettings.readsReplies
        brain.onDictation = onDictation
        let log = BrainSettings.benchmarkLog
        brain.onTurnTimed = { timing in Task.detached { log.append(timing) } }
        let fallbackMouth = parts.fallbackMouth
        let onUserTurn = parts.onUserTurn
        brain.onUserTurn = { [weak brain, weak fallbackMouth] turn in
            if let brain, let fallbackMouth, !fallbackMouth.usingFallback, brain.providers.mouth != providers.mouth {
                brain.providers.mouth = providers.mouth
                brain.record(.fallback(part: "mouth", message: "back on \(providers.mouth)"))
            }
            onUserTurn?(turn)
        }
        parts.fallbackEars?.onNotice = { [weak brain] notice in
            brain?.record(.fallback(part: "ears", message: notice))
            brain?.notice(notice)
            brain?.providers.ears = "iphone-fallback"
        }
        fallbackMouth?.onNotice = { [weak brain] notice in
            brain?.record(.fallback(part: "mouth", message: notice))
            brain?.notice(notice)
            brain?.providers.mouth = "iphone-fallback"
        }
        parts.interruptions? { [weak brain] began in brain?.audioInterrupted(began) }
        let conversationLog = startLog(brain: brain, host: host, providers: providers, exec: exec)
        brain.onEnded = { [weak self] in
            self?.expanded = false
            MicModeMonitor.shared.voiceModeEnded()
            self?.finishLog(conversationLog)
        }
        self.brain = brain
        #if !targetEnvironment(macCatalyst)
            activity.follow(brain)
        #endif
        Task {
            await brain.start()
            if let notice = selection.notice, parts.live == nil {
                brain.record(.notice(notice))
                brain.notice(notice)
            }
        }
    }

    func end(reason: String) {
        brain?.end(reason: reason)
    }

    private func startLog(
        brain: VoiceBrain, host: HostConfig, providers: BenchmarkProviders,
        exec: @escaping @MainActor (String) async -> String?
    ) -> ConversationLog? {
        mirror?.stop()
        mirror = nil
        guard BrainSettings.logsEnabled else { return nil }
        let store = BrainSettings.logStore
        let hostID = host.id.uuidString
        let log = ConversationLog(store: store, hostID: hostID, secrets: BrainSettings.secrets)
        log.record(.sessionStart(BrainSettings.sessionInfo(host: host, providers: providers)))
        brain.log = log
        let mirror = ConversationLogMirror(
            store: store, hostID: hostID,
            root: BrainSettings.isUITest ? ConversationLogMirror.testRoot : ConversationLogMirror.homeRoot, exec: exec)
        mirror.start()
        self.mirror = mirror
        return log
    }

    private func finishLog(_ log: ConversationLog?) {
        guard let log else { return }
        log.close()
        let mirror = mirror
        mirror?.stop()
        Task {
            await Task.detached { log.drain() }.value
            await mirror?.sync()
        }
    }

    struct Parts {
        var ears: VoiceEars
        var mouth: VoiceMouth
        var lifecycle: VoiceBrain.Audio
        var fallbackEars: FallbackEars?
        var fallbackMouth: FallbackMouth?
        var live: LiveVoice?
        var onUserTurn: ((UserTurn) -> Void)?
        var interruptions: ((@escaping (Bool) -> Void) -> Void)?
    }

    private func makeLiveParts(_ selection: SpeechSelection) -> Parts? {
        #if os(iOS) && !targetEnvironment(macCatalyst)
            let audio = DuplexAudio()
            self.audio = audio
            report_ = { [weak audio] in audio?.report ?? "-" }
            let key = BrainSettings.sonioxKey ?? ""
            let onDevice: @MainActor () -> VoiceEars = { OnDeviceEars(audio: audio) }
            let system = SystemMouth(
                audio: audio, voiceIdentifier: UserDefaults.standard.string(forKey: BrainSettings.voiceKey))
            var parts = Parts(ears: TextEars(), mouth: system, lifecycle: .none)
            let liveKey = BrainSettings.liveKey
            if liveKey != nil {
                parts.ears = OnDeviceEars(audio: audio, flushAfter: 0.5)
            } else if selection.ears == .soniox {
                let soniox = SonioxEars(
                    apiKey: key, microphone: audio, turnEnd: BrainSettings.turnEnd,
                    permission: { await AVAudioApplication.requestRecordPermission() })
                let wrapped = FallbackEars(primary: soniox, fallback: onDevice)
                parts.fallbackEars = wrapped
                parts.ears = wrapped
            } else {
                parts.ears = onDevice()
            }
            var soniox: SonioxMouth?
            if let liveKey {
                let live = LiveVoice(apiKey: liveKey) { [weak audio] in audio?.line }
                parts.live = live
                let wrapped = FallbackMouth(primary: live, fallback: system)
                parts.fallbackMouth = wrapped
                parts.mouth = wrapped
                report_ = { [weak audio, weak live] in "\(audio?.report ?? "-") live=\(live?.report ?? "-")" }
            } else if selection.mouth == .soniox {
                let primary = SonioxMouth(apiKey: key, voice: BrainSettings.sonioxVoice) { [weak audio] in audio?.line }
                soniox = primary
                let wrapped = FallbackMouth(primary: primary, fallback: system)
                parts.fallbackMouth = wrapped
                parts.mouth = wrapped
            }
            let archive =
                UserDefaults.standard.bool(forKey: BrainSettings.saveAudioKey) ? BrainSettings.audioArchive : nil
            let live = parts.live
            parts.lifecycle = VoiceBrain.Audio(
                start: {
                    try audio.start()
                    soniox?.prepare()
                    if let live {
                        audio.setLiveSink(live.sink)
                        live.start()
                    }
                    guard let archive else { return }
                    let resampler = PCM16Resampler()
                    audio.setRecorder { buffer in
                        if let pcm = resampler.convert(buffer) {
                            archive.append(pcm, at: ProcessInfo.processInfo.systemUptime)
                        }
                    }
                },
                stop: {
                    soniox?.shutdown()
                    live?.shutdown()
                    audio.stop()
                })
            if let archive {
                parts.onUserTurn = { turn in
                    guard let start = turn.speechStart else { return }
                    Task.detached {
                        try? archive.save(
                            turn: turn.turn, text: turn.text, speechStart: start, speechEnd: turn.speechEnd,
                            ears: turn.providers.ears, mouth: turn.providers.mouth, model: turn.providers.model)
                    }
                }
            }
            parts.interruptions = { handler in audio.onInterruption = handler }
            return parts
        #else
            return nil
        #endif
    }
}
