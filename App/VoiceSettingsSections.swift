import BrainKit
import KeyKit
import Models
import SwiftUI
import VoiceKit

struct VoiceSettingsSections: View {
    @EnvironmentObject private var store: AppStore
    var developerMode: Bool
    @AppStorage(AppSettings.terminalThemeKey) private var themeName = TerminalTheme.defaultTheme.name
    @AppStorage(BrainSettings.baseURLKey) private var brainURL = ""
    @AppStorage(BrainSettings.voiceKey) private var systemVoice = ""
    @AppStorage(BrainSettings.sonioxVoiceKey) private var sonioxVoice = SonioxTTS.defaultVoice
    @AppStorage(BrainSettings.earsKey) private var earsRaw = ""
    @AppStorage(BrainSettings.mouthKey) private var mouthRaw = ""
    @AppStorage(BrainSettings.turnEndKey) private var turnEnd = TurnEnd.balanced
    @AppStorage(BrainSettings.saveAudioKey) private var saveAudio = false
    @AppStorage(BrainSettings.readRepliesKey) private var readReplies = ""
    @AppStorage(BrainSettings.logsKey) private var logsRaw = ""
    @AppStorage(BrainSettings.liveVoiceKey) private var liveVoice = ""
    @State private var openAIKeySaved = BrainSettings.openAIKey != nil
    @State private var brainKeySaved = PasswordVault.get(account: BrainSettings.apiKeyAccount) != nil
    @State private var sonioxKeySaved = BrainSettings.sonioxKey != nil
    @State private var systemVoices: [VoiceChoice] = []
    @State private var lastTurn: TurnTiming?
    @State private var shared: SharedFile?
    @State private var exportFailure: ExportFailure?
    @ObservedObject private var mic = MicModeMonitor.shared

    var body: some View {
        Group {
            brainSection
            speechSection
            liveSection
            logsSection
            benchmarkSection
        }
        .onAppear {
            systemVoices = SpeechVoices.ranked(SpeechVoices.installed())
            lastTurn = BrainSettings.benchmarkLog.last
        }
        .onReceive(store.voice.$keysRevision) { _ in
            brainKeySaved = PasswordVault.get(account: BrainSettings.apiKeyAccount) != nil
            sonioxKeySaved = BrainSettings.sonioxKey != nil
            openAIKeySaved = BrainSettings.openAIKey != nil
        }
        .sheet(item: $shared) { file in ActivitySheet(url: file.url) }
    }

    private var ears: Binding<SpeechProvider> {
        Binding(
            get: { SpeechProvider(rawValue: earsRaw) ?? SpeechSelection.defaultProvider(hasSonioxKey: sonioxKeySaved) },
            set: { earsRaw = $0.rawValue })
    }

    private var mouth: Binding<SpeechProvider> {
        Binding(
            get: {
                SpeechProvider(rawValue: mouthRaw) ?? SpeechSelection.defaultProvider(hasSonioxKey: sonioxKeySaved)
            },
            set: { mouthRaw = $0.rawValue })
    }

    private var liveSection: some View {
        Section {
            Toggle(
                "Live voice",
                isOn: Binding(get: { liveVoice == "on" }, set: { liveVoice = $0 ? "on" : "off" })
            )
            .accessibilityIdentifier("settings.live.on")
            KeychainKeyRow(
                title: "OpenAI key", account: BrainSettings.openAIKeyAccount, saved: $openAIKeySaved,
                id: "settings.live.key")
        } header: {
            Text("Live voice (beta)").pageNote()
        } footer: {
            VoiceSyncNote(
                text: liveVoice == "on" && !openAIKeySaved
                    ? "Add an OpenAI key to use it. Until then voice mode uses the Speech settings above."
                    : "Talks through OpenAI and bills by the minute. The voice brain above still does the work. "
                        + "Without a connection, the on-device voice takes over."
            ).pageNote()
        }
    }

    private var brainSection: some View {
        Section {
            FormRow("Endpoint") {
                TextField("Endpoint", text: $brainURL, prompt: .hint("https://…/v1", themeName: themeName))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("settings.brain.endpoint")
                    .steadyFieldHeight()
            }
            KeychainKeyRow(
                title: "API key", account: BrainSettings.apiKeyAccount, saved: $brainKeySaved, id: "settings.brain.key")
            BrainModelRows(endpoint: brainURL, keySaved: brainKeySaved)
            Toggle(
                "Read replies aloud",
                isOn: Binding(
                    get: { BrainSettings.readsReplies(readReplies) }, set: { readReplies = $0 ? "on" : "off" })
            )
            .accessibilityIdentifier("settings.brain.readReplies")
        } header: {
            Text("Voice brain").pageNote()
        } footer: {
            VoiceSyncNote(text: "Any OpenAI-compatible Chat Completions endpoint.").pageNote()
        }
    }

    private var speechSection: some View {
        Section {
            Picker("Ears", selection: ears) {
                ForEach(SpeechProvider.allCases) { Text($0.label).tag($0) }
            }
            .accessibilityIdentifier("settings.speech.ears")
            if ears.wrappedValue == .soniox {
                Picker("Turn end", selection: $turnEnd) {
                    ForEach(TurnEnd.allCases) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("settings.speech.turnEnd")
            }
            Picker("Mouth", selection: mouth) {
                ForEach(SpeechProvider.allCases) { Text($0.label).tag($0) }
            }
            .accessibilityIdentifier("settings.speech.mouth")
            NavigationLink {
                VoicePickerScreen(mouth: mouth.wrappedValue)
            } label: {
                LabeledContent("Voice", value: voiceName)
            }
            .accessibilityIdentifier("settings.speech.voice")
            KeychainKeyRow(
                title: "Soniox key", account: BrainSettings.sonioxKeyAccount, saved: $sonioxKeySaved,
                id: "settings.speech.sonioxKey")
            #if !targetEnvironment(macCatalyst)
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Microphone mode", value: mic.preferred.label)
                    Text(MicMode.explanation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.speech.micMode")
                .onAppear { mic.refresh() }
            #endif
        } header: {
            Text("Speech").pageNote()
        } footer: {
            Text(
                mouth.wrappedValue == .soniox || ears.wrappedValue == .soniox
                    ? "Soniox streams audio to soniox.com and bills per use. Without a key, on-device speech is used."
                    : "On-device speech needs no key. Add voices in Settings, Accessibility, Spoken Content."
            )
            .pageNote()
        }
    }

    private var logsSection: some View {
        Section {
            Toggle(
                "Save conversation logs",
                isOn: Binding(get: { logsRaw != "off" }, set: { logsRaw = $0 ? "on" : "off" })
            )
            .accessibilityIdentifier("settings.logs.save")
            exportRow("Share logs…", id: "settings.logs.share", make: BenchmarkExport.logs)
            Button("Delete logs", role: .destructive) {
                BrainSettings.logStore.deleteAll()
                exportFailure = nil
            }
            .accessibilityIdentifier("settings.logs.delete")
        } header: {
            Text("Conversation logs").pageNote()
        } footer: {
            Text(
                "Each voice session is saved on this device for 30 days and copied to "
                    + "~/.local/share/pocketshell/voice-logs on the host. Keys are never saved."
            )
            .pageNote()
        }
    }

    private var benchmarkSection: some View {
        Section {
            Toggle("Save audio for benchmark", isOn: $saveAudio)
                .accessibilityIdentifier("settings.benchmark.saveAudio")
            if developerMode {
                LabeledContent("Last turn", value: lastTurn?.summary ?? "No turn yet")
                    .accessibilityIdentifier("settings.benchmark.lastTurn")
            }
            exportRow("Export timings (CSV)", id: "settings.benchmark.exportTimings", make: BenchmarkExport.timings)
            exportRow("Export saved audio", id: "settings.benchmark.exportAudio", make: BenchmarkExport.audio)
            Button("Delete benchmark data", role: .destructive) {
                BrainSettings.benchmarkLog.clear()
                BrainSettings.audioArchive.clear()
                lastTurn = nil
                exportFailure = nil
            }
            .accessibilityIdentifier("settings.benchmark.clear")
        } header: {
            Text("Benchmark").pageNote()
        } footer: {
            Text("Times each voice turn. Saved audio stays on this device until you export it.").pageNote()
        }
    }

    private func exportRow(_ title: String, id: String, make: @escaping () throws -> URL) -> some View {
        HStack(spacing: 12) {
            Button(title) { share(make, from: id) }
                .accessibilityIdentifier(id)
            if let exportFailure, exportFailure.action == id {
                Spacer(minLength: 0)
                Text(exportFailure.message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("\(id).error")
            }
        }
    }

    private func share(_ make: () throws -> URL, from action: String) {
        do {
            exportFailure = nil
            shared = SharedFile(url: try make())
        } catch {
            exportFailure = ExportFailure(action: action, message: error.localizedDescription)
        }
    }

    private var voiceName: String {
        if mouth.wrappedValue == .soniox { return sonioxVoice.isEmpty ? SonioxTTS.defaultVoice : sonioxVoice }
        return systemVoices.first { $0.id == systemVoice }?.name ?? "Best installed"
    }
}

struct KeychainKeyRow: View {
    @EnvironmentObject private var store: AppStore
    var title: String
    var account: String
    @Binding var saved: Bool
    var id: String
    @AppStorage(AppSettings.terminalThemeKey) private var themeName = TerminalTheme.defaultTheme.name
    @State private var draft = ""

    var body: some View {
        if saved {
            LabeledContent(title) {
                HStack(spacing: 12) {
                    Text("Saved").foregroundStyle(.secondary)
                        .accessibilityIdentifier("\(id).saved")
                    Button("Remove", role: .destructive) {
                        store.voice.setKey("", account: account)
                        saved = false
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("\(id).remove")
                }
            }
        } else {
            HStack(spacing: 12) {
                FormRow(title) {
                    SecureField(title, text: $draft, prompt: .hint("Paste key", themeName: themeName))
                        .textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never)
                        .onSubmit(save)
                        .accessibilityIdentifier(id)
                        .steadyFieldHeight()
                }
                if !draft.isEmpty {
                    Button("Save", action: save)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("\(id).save")
                }
            }
        }
    }

    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        store.voice.setKey(key, account: account)
        draft = ""
        saved = true
    }
}

private struct ExportFailure {
    var action: String
    var message: String
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

enum BenchmarkExport {
    struct Empty: LocalizedError {
        var errorDescription: String? { "Nothing recorded yet" }
    }

    static func timings() throws -> URL {
        let log = BrainSettings.benchmarkLog
        guard log.hasTimings else { throw Empty() }
        let target = exportDirectory().appendingPathComponent("pocketshell-voice-timings.csv")
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: log.csvURL, to: target)
        return target
    }

    static func audio() throws -> URL {
        let archive = BrainSettings.audioArchive
        guard !archive.entries.isEmpty else { throw Empty() }
        return try zip(archive.directory, name: "pocketshell-voice-audio.zip")
    }

    static func logs() throws -> URL {
        let store = BrainSettings.logStore
        guard !store.isEmpty else { throw Empty() }
        return try zip(store.directory, name: "pocketshell-voice-logs.zip")
    }

    private static func zip(_ directory: URL, name: String) throws -> URL {
        let target = exportDirectory().appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        var coordinated: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading, error: &coordinated) {
            zip in
            do {
                try FileManager.default.copyItem(at: zip, to: target)
            } catch {
                copyError = error
            }
        }
        if let error = copyError ?? coordinated { throw error }
        return target
    }

    private static func exportDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceBenchmarkExport")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
