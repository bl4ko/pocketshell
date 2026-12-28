import KeyKit
import Models
import SwiftUI
import TerminalUI
import UniformTypeIdentifiers
import VoiceKit

enum AppSettings {
    static let terminalThemeKey = "pocketshell.terminalTheme"
    static let appLockKey = "pocketshell.appLock"
    static let agentNotifyKey = "pocketshell.agentNotify"
    static let iCloudSyncKey = "pocketshell.iCloudSync"
    static let iCloudCredentialsSyncKey = "pocketshell.iCloudCredentialsSync"
    static let tmuxTabsExpandedKey = "pocketshell.tmuxTabsExpanded"
    static let tmuxExpandedSessionsKeyPrefix = "pocketshell.tmuxExpandedSessions"
    static let collapsedTabGroupsKeyPrefix = "pocketshell.collapsedTabGroups"
    static let uiScaleKey = "pocketshell.uiScale"
    static let developerModeKey = "pocketshell.developerMode"
    static let pushRelayURLKey = "pocketshell.pushRelayURL"
    static let herdrAgentKindKey = "pocketshell.herdrAgentKind"
    static let herdrShowShellsKey = "pocketshell.herdrShowShells"
}

struct ConfigDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var monitor: SessionMonitor
    @AppStorage(AppSettings.terminalThemeKey) private var themeName = TerminalTheme.defaultTheme.name
    @AppStorage(AppSettings.appLockKey) private var appLock = false
    @AppStorage(AppSettings.agentNotifyKey) private var agentNotify = false
    @AppStorage(AppSettings.iCloudSyncKey) private var iCloudSync = false
    @AppStorage(AppSettings.iCloudCredentialsSyncKey) private var iCloudCredentialsSync = false
    @AppStorage(AppSettings.developerModeKey) private var developerMode = false
    @StateObject private var pushRelay = PushRelayClient.shared
    @State private var pushRelayURL = UserDefaults.standard.string(forKey: AppSettings.pushRelayURLKey) ?? ""
    @State private var pushPairingSecret = ""
    @State private var exportDocument: ConfigDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var pendingImport: PendingConfigImport?
    @State private var importResult: String?
    var body: some View {
        List {
            Section {
                Toggle("Require Face ID", isOn: $appLock)
            } header: {
                Text("Security").pageNote()
            } footer: {
                Text("Locks the app after 30 seconds in background. Takes effect on next launch.").pageNote()
            }
            Section {
                Toggle("Notify when agents finish", isOn: $agentNotify)
                    .onChange(of: agentNotify) { _, on in
                        if on {
                            SessionMonitor.requestAuthorization()
                            monitor.startPolling()
                        } else {
                            monitor.stopPolling()
                        }
                        Task { await pushRelay.notificationSettingChanged(on) }
                    }
            } header: {
                Text("Agents").pageNote()
            } footer: {
                Text(
                    "Uses Herdr's semantic agent state when available. Foreground polling also supports tmux. Configure push below for reliable lock-screen alerts."
                )
                .pageNote()
            }
            #if !targetEnvironment(macCatalyst)
                VoiceSettingsSections(developerMode: developerMode)
            #endif
            Section {
                FormRow("Worker URL") {
                    TextField(
                        "Worker URL", text: $pushRelayURL, prompt: .hint("https://….workers.dev", themeName: themeName)
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("settings.push.url")
                    .steadyFieldHeight()
                }
                FormRow("Pairing secret") {
                    SecureField(
                        "Pairing secret", text: $pushPairingSecret,
                        prompt: .hint(pushRelay.isConfigured ? "Saved" : "Required", themeName: themeName)
                    )
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("settings.push.secret")
                    .steadyFieldHeight()
                }
                Button("Save and register this iPhone") {
                    Task {
                        do {
                            try await pushRelay.configure(urlString: pushRelayURL, pairingSecret: pushPairingSecret)
                            pushPairingSecret = ""
                        } catch {
                            pushRelay.report(error)
                        }
                    }
                }
                .disabled(pushRelayURL.isEmpty || pushRelay.isWorking)
                .onChange(of: pushRelay.configuredURL) { _, url in pushRelayURL = url ?? "" }
                if pushRelay.isConfigured {
                    ForEach(store.hosts) { host in
                        Button("Install Herdr push on \(host.name)") {
                            Task { await pushRelay.installPlugin(on: host, store: store) }
                        }
                        .disabled(pushRelay.isWorking)
                    }
                }
                if let pending = pushRelay.pendingPairing {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Push relay discovered on \(pending.hostName)")
                            .font(.subheadline.weight(.semibold))
                        Text(pending.provision.url)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Use Push Relay") {
                                Task { await pushRelay.confirmPairing(pending) }
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Ignore", role: .cancel) {
                                pushRelay.dismissPendingPairing()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
                if let status = pushRelay.status {
                    Text(status)
                }
            } header: {
                Text("Push notifications").pageNote()
            } footer: {
                Text(
                    "The pairing secret stays in this device's Keychain. Each host receives a separate credential over SSH. Hosts provisioned by Ansible need no button here."
                )
                .pageNote()
            }
            Section {
                Toggle("Sync config with iCloud Keychain", isOn: $iCloudSync)
                    .accessibilityIdentifier("settings.icloudSync")
                    .onChange(of: iCloudSync) { _, enabled in
                        store.setCloudSyncEnabled(enabled)
                    }
                Toggle("Include SSH keys, VNC passwords and voice keys", isOn: $iCloudCredentialsSync)
                    .accessibilityIdentifier("settings.icloudCredentialsSync")
                    .disabled(!iCloudSync)
                    .onChange(of: iCloudCredentialsSync) { _, enabled in
                        store.setCredentialsSyncEnabled(enabled)
                    }
                Button("Export config…") {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    guard let data = try? encoder.encode(store.exportConfig()) else { return }
                    exportDocument = ConfigDocument(data: data)
                    exporting = true
                }
                Button("Import config…") {
                    importing = true
                }
            } header: {
                Text("Config").pageNote()
            } footer: {
                if let error = store.configSyncError {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(
                        "Credential sync uses one portable PocketShell SSH key across devices. Install its public key on hosts once. Turning sync off doesn't erase credentials already received."
                    )
                    .pageNote()
                }
            }
            Section {
                ForEach(TerminalTheme.all) { theme in
                    let preview = ThemePreview(theme: theme)
                    let selected = theme.name == themeName
                    Button {
                        themeName = theme.name
                    } label: {
                        HStack {
                            themePreview(preview)
                            Text(theme.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .accessibilityLabel(preview.accessibilityLabel)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings.theme.\(theme.name)")
                }
            } header: {
                Text("App + terminal theme").pageNote()
            }
            Section {
                Toggle("Developer Mode", isOn: $developerMode)
            } header: {
                Text("Diagnostics").pageNote()
            } footer: {
                Text(
                    "Adds Copy Debug Report to the terminal menu. Reports include session and window names, but never credentials or terminal contents."
                )
                .pageNote()
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: $exporting,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "pocketshell-config"
        ) { _ in }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            guard let data = try? Data(contentsOf: url),
                let config = try? JSONDecoder().decode(ConfigExport.self, from: data)
            else {
                importResult = "Import failed — not a pocketshell config file."
                return
            }
            pendingImport = PendingConfigImport(config: config)
        }
        .sheet(item: $pendingImport) { item in
            ConfigImportReviewSheet(
                config: item.config,
                existingHosts: store.hosts,
                onConfirm: { options in
                    let applied = store.importConfig(item.config, options: options)
                    pendingImport = nil
                    importResult =
                        "Imported \(applied.hosts.count) hosts, \(applied.vncHosts.count) desktops, \(applied.snippets.count) snippets."
                },
                onCancel: { pendingImport = nil }
            )
        }
        .alert(importResult ?? "", isPresented: importAlertShown) {
            Button("OK") { importResult = nil }
        }
        .paperScreen()
    }

    private var importAlertShown: Binding<Bool> {
        Binding(
            get: { importResult != nil },
            set: { if !$0 { importResult = nil } }
        )
    }

    private func themePreview(_ preview: ThemePreview) -> some View {
        let edge = Color(hexRGB: ThemePreview.edge)
        return HStack(spacing: 0) {
            Image(systemName: preview.lightApp ? "sun.max.fill" : "moon.fill")
                .font(.system(size: 10))
                .foregroundStyle(Color(hexRGB: preview.appAccent))
                .frame(width: 22, height: 18)
                .background(Color(hexRGB: preview.appBackground))
            edge.frame(width: 1, height: 18)
            HStack(spacing: 2) {
                ForEach(Array(preview.terminalColors.enumerated()), id: \.offset) { _, hex in
                    Circle()
                        .fill(Color(hexRGB: hex))
                        .frame(width: 8, height: 8)
                }
            }
            .padding(.horizontal, 5)
            .frame(height: 18)
            .background(Color(hexRGB: preview.terminalBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(edge, lineWidth: 1))
    }
}

private struct PendingConfigImport: Identifiable {
    let id = UUID()
    let config: ConfigExport
}

private struct ConfigImportReviewSheet: View {
    let config: ConfigExport
    let existingHosts: [HostConfig]
    let onConfirm: (ConfigImportOptions) -> Void
    let onCancel: () -> Void
    @State private var options = ConfigImportOptions.safeDefault

    var body: some View {
        let summary = config.importSummary(existingHosts: existingHosts, voiceBaseURLKey: BrainSettings.baseURLKey)
        NavigationStack {
            Form {
                Section("Summary") {
                    Text("\(summary.newHosts.count) new hosts")
                    if !summary.overwrittenHosts.isEmpty {
                        Text("\(summary.overwrittenHosts.count) existing hosts would be overwritten")
                            .foregroundStyle(.orange)
                    }
                    if summary.vncHostCount > 0 {
                        Text("\(summary.vncHostCount) VNC desktops")
                    }
                    if summary.snippetCount > 0 {
                        Text("\(summary.snippetCount) snippets")
                    }
                    if summary.knownHostsCount > 0 {
                        Text("\(summary.knownHostsCount) SSH known host keys")
                    }
                    if let voiceURL = summary.voiceBaseURL {
                        Text("Voice endpoint: \(voiceURL)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.orange)
                    }
                }
                if !summary.hostsWithOnConnect.isEmpty {
                    Section("On-connect commands") {
                        ForEach(summary.hostsWithOnConnect) { host in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(host.name).font(.subheadline.weight(.semibold))
                                Text(host.onConnectCommand ?? "")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
                Section("Sensitive items (off by default)") {
                    if !summary.overwrittenHosts.isEmpty {
                        Toggle("Overwrite existing hosts", isOn: $options.allowHostOverwrites)
                    }
                    if !summary.hostsWithOnConnect.isEmpty {
                        Toggle("Include on-connect commands", isOn: $options.allowOnConnectCommands)
                    }
                    if summary.knownHostsCount > 0 {
                        Toggle("Trust imported SSH host keys", isOn: $options.includeKnownHosts)
                    }
                    if summary.hasVoiceSettings {
                        Toggle("Import voice settings", isOn: $options.includeVoice)
                        if options.includeVoice, summary.voiceBaseURL != nil {
                            Text("Changing the voice endpoint origin clears the saved Voice Brain API key.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Review Config Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { onConfirm(options) }
                        .accessibilityIdentifier("config.import.confirm")
                }
            }
        }
    }
}
