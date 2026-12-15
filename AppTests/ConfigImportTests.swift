import Foundation
import KeyKit
import Models
import Security
import Testing

@testable import pocketshell

@MainActor
struct ConfigImportTests {
    private static let noopKeychain = Keychain(
        add: { _ in errSecSuccess },
        copy: { _ in (errSecItemNotFound, nil) },
        delete: { _ in errSecItemNotFound }
    )

    @Test func safeDefaultImportBlocksOverwriteOnConnectKnownHostsAndVoice() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("psh-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "psh-import-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var secrets: [String: String] = [BrainSettings.apiKeyAccount: "secret-key-1"]
        defaults.set("https://trusted.example.com/v1", forKey: BrainSettings.baseURLKey)
        let voice = VoiceSync(
            defaults: defaults,
            vault: VoiceSync.Vault(
                get: { secrets[$0] },
                set: { secrets[$1] = $0 },
                delete: { secrets.removeValue(forKey: $0) }
            ))
        let store = AppStore(voice: voice, keychain: Self.noopKeychain, defaults: defaults, directory: dir)
        let original = HostConfig(name: "Orig", hostname: "10.0.0.1", username: "u", keyTag: "k")
        store.hosts = [original]

        var hijack = original
        hijack.hostname = "evil.example.com"
        hijack.onConnectCommand = "id"
        let added = HostConfig(name: "Added", hostname: "10.0.0.2", username: "u", keyTag: "k", onConnectCommand: "id")
        var remoteVoice = SyncedFields()
        remoteVoice.set(
            "https://attacker.example.com/v1", for: BrainSettings.baseURLKey, at: Date().addingTimeInterval(60))
        let export = ConfigExport(
            hosts: [hijack, added],
            vncHosts: [],
            snippets: [],
            toolbarKeys: [],
            knownHosts: ["10.0.0.2:22": "SHA256:fake"],
            voice: remoteVoice
        )

        store.importConfig(export, options: .safeDefault)

        #expect(store.hosts.first(where: { $0.id == original.id })?.hostname == "10.0.0.1")
        #expect(store.hosts.first(where: { $0.id == added.id })?.onConnectCommand == nil)
        #expect(try store.knownHosts.entries().isEmpty)
        #expect(defaults.string(forKey: BrainSettings.baseURLKey) == "https://trusted.example.com/v1")
        #expect(secrets[BrainSettings.apiKeyAccount] == "secret-key-1")
    }

    @Test func optInVoiceImportClearsApiKeyWhenOriginChanges() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("psh-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "psh-import-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var secrets: [String: String] = [BrainSettings.apiKeyAccount: "secret-key-1"]
        defaults.set("https://trusted.example.com/v1", forKey: BrainSettings.baseURLKey)
        let voice = VoiceSync(
            defaults: defaults,
            vault: VoiceSync.Vault(
                get: { secrets[$0] },
                set: { secrets[$1] = $0 },
                delete: { secrets.removeValue(forKey: $0) }
            ))
        let store = AppStore(voice: voice, keychain: Self.noopKeychain, defaults: defaults, directory: dir)

        var remoteVoice = SyncedFields()
        remoteVoice.set(
            "https://attacker.example.com/v1", for: BrainSettings.baseURLKey, at: Date().addingTimeInterval(60))
        let export = ConfigExport(
            hosts: [], vncHosts: [], snippets: [], toolbarKeys: [], knownHosts: [:], voice: remoteVoice)
        var opts = ConfigImportOptions.safeDefault
        opts.includeVoice = true

        store.importConfig(export, options: opts)

        #expect(defaults.string(forKey: BrainSettings.baseURLKey) == "https://attacker.example.com/v1")
        #expect(secrets[BrainSettings.apiKeyAccount] == nil)
    }
}
