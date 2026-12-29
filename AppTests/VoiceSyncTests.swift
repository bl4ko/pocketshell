import Foundation
import Models
import Testing

@testable import pocketshell

@MainActor
struct VoiceSyncTests {
    @MainActor
    final class Keychain {
        var items: [String: String] = [:]
        var vault: VoiceSync.Vault {
            VoiceSync.Vault(
                get: { self.items[$0] }, set: { self.items[$1] = $0 }, delete: { self.items[$0] = nil })
        }
    }

    @MainActor
    final class Device {
        let name = "voice-sync-\(UUID().uuidString)"
        let defaults: UserDefaults
        let keychain = Keychain()
        let debounce: DispatchQueue.SchedulerTimeType.Stride
        private(set) lazy var sync = VoiceSync(defaults: defaults, vault: keychain.vault, debounce: debounce)

        init(_ settings: [String: String] = [:], debounce: DispatchQueue.SchedulerTimeType.Stride = .milliseconds(20)) {
            self.debounce = debounce
            defaults = UserDefaults(suiteName: name)!
            for (key, value) in settings { defaults.set(value, forKey: key) }
        }

        func relaunched() -> VoiceSync { VoiceSync(defaults: defaults, vault: keychain.vault, debounce: debounce) }

        var settings: [String: String] {
            VoiceSync.settingKeys.reduce(into: [:]) { $0[$1] = defaults.string(forKey: $1) }
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: name) }
    }

    private let configured = [
        BrainSettings.baseURLKey: "https://example.com/v1", BrainSettings.modelKey: "small",
        BrainSettings.earsKey: "soniox", BrainSettings.mouthKey: "soniox",
        BrainSettings.sonioxVoiceKey: "Grace", BrainSettings.turnEndKey: "fast",
        BrainSettings.readRepliesKey: "off", BrainSettings.logsKey: "on",
        BrainSettings.liveVoiceKey: "on",
    ]
    private let later = Date().addingTimeInterval(3600)

    @Test func anEmptyDeviceThatWritesFirstDoesNotWipeTheConfiguredOne() {
        let phone = Device(configured)
        let pad = Device()

        #expect(!pad.sync.receive(settings: nil))
        let cloud = pad.sync.settings()
        #expect(cloud == SyncedFields())

        #expect(phone.sync.receive(settings: cloud), "the phone must upload what the cloud lacks")
        #expect(phone.settings == configured)

        #expect(!pad.sync.receive(settings: phone.sync.settings()))
        #expect(pad.settings == configured)
        #expect(pad.relaunched().settings() == phone.sync.settings())
    }

    @Test func anEditReachesTheOtherDeviceAndAClearedFieldToo() {
        let phone = Device(configured)
        let pad = Device()
        pad.sync.receive(settings: phone.sync.settings())

        pad.defaults.set("large", forKey: BrainSettings.modelKey)
        pad.defaults.removeObject(forKey: BrainSettings.sonioxVoiceKey)
        let edited = pad.sync.settings(now: later)
        #expect(edited.fields[BrainSettings.modelKey] == .init(value: "large", updatedAt: later))

        #expect(!phone.sync.receive(settings: edited))
        #expect(phone.settings[BrainSettings.modelKey] == "large")
        #expect(phone.settings[BrainSettings.sonioxVoiceKey] == nil)
        #expect(phone.settings[BrainSettings.baseURLKey] == "https://example.com/v1")
    }

    @Test func theConversationLogSwitchSyncsAndAnUntouchedDeviceKeepsItOn() {
        let phone = Device(configured)
        let pad = Device()
        pad.sync.receive(settings: phone.sync.settings())
        #expect(pad.defaults.string(forKey: BrainSettings.logsKey) == "on")

        phone.defaults.set("off", forKey: BrainSettings.logsKey)
        let edited = phone.sync.settings(now: later)
        #expect(edited.fields[BrainSettings.logsKey] == .init(value: "off", updatedAt: later))
        pad.sync.receive(settings: edited)
        #expect(pad.defaults.string(forKey: BrainSettings.logsKey) == "off")

        let fresh = Device()
        #expect(phone.sync.receive(settings: fresh.sync.settings()))
        #expect(phone.defaults.string(forKey: BrainSettings.logsKey) == "off", "an empty device never turns it back on")
    }

    @Test func settingsOutsideTheSyncedSetStayLocal() {
        let phone = Device([BrainSettings.voiceKey: "com.apple.voice.example", BrainSettings.modelKey: "small"])
        phone.defaults.set(true, forKey: BrainSettings.saveAudioKey)
        #expect(Array(phone.sync.settings().fields.keys) == [BrainSettings.modelKey])
    }

    @Test func onlyAUserEditAsksForAnUpload() async throws {
        let phone = Device(configured)
        let pad = Device()
        var uploads = 0
        pad.sync.onSettingsEdit = { uploads += 1 }

        pad.sync.receive(settings: phone.sync.settings())
        try await Task.sleep(for: .milliseconds(50))
        #expect(uploads == 0, "received values must not be uploaded again")

        pad.defaults.set("large", forKey: BrainSettings.modelKey)
        for _ in 0..<50 where uploads == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(uploads == 1)
        #expect(pad.sync.settings().fields[BrainSettings.modelKey]?.value == "large")
    }

    @Test func keysSyncAndRemovalPropagates() {
        let phone = Device()
        let pad = Device()
        var uploads = 0
        var shown = 0
        phone.sync.onKeysEdit = { uploads += 1 }
        let watching = pad.sync.$keysRevision.dropFirst().sink { _ in shown += 1 }
        defer { watching.cancel() }

        phone.sync.setKey("secret-a", account: BrainSettings.apiKeyAccount)
        phone.sync.setKey("secret-s", account: BrainSettings.sonioxKeyAccount)
        #expect(uploads == 2)

        #expect(!pad.sync.receive(keys: phone.sync.keys()))
        #expect(pad.keychain.items == phone.keychain.items)
        #expect(shown == 1, "an open Settings screen must refresh its Saved rows")

        pad.sync.setKey("", account: BrainSettings.apiKeyAccount, now: later)
        #expect(!phone.sync.receive(keys: pad.sync.keys()))
        #expect(phone.keychain.items == [BrainSettings.sonioxKeyAccount: "secret-s"])

        #expect(phone.sync.receive(keys: nil), "an older build dropped the block: upload it again")
        #expect(phone.keychain.items == [BrainSettings.sonioxKeyAccount: "secret-s"])
    }

    @Test func theLiveVoiceSwitchAndItsKeyReachTheOtherDevices() {
        let phone = Device([BrainSettings.liveVoiceKey: "on"])
        let pad = Device()
        phone.sync.setKey("secret-o", account: BrainSettings.openAIKeyAccount)

        pad.sync.receive(settings: phone.sync.settings())
        pad.sync.receive(keys: phone.sync.keys())
        #expect(pad.defaults.string(forKey: BrainSettings.liveVoiceKey) == "on")
        #expect(pad.keychain.items == [BrainSettings.openAIKeyAccount: "secret-o"])
    }

    @Test func aDeviceWithoutKeysNeverRemovesTheCloudKeys() {
        let phone = Device()
        phone.keychain.items[BrainSettings.apiKeyAccount] = "secret-a"
        let pad = Device()

        #expect(pad.sync.keys() == SyncedFields())
        #expect(phone.sync.receive(keys: pad.sync.keys()))
        #expect(phone.keychain.items[BrainSettings.apiKeyAccount] == "secret-a")

        pad.sync.receive(keys: phone.sync.keys())
        pad.keychain.items = [:]
        let restored = pad.relaunched()
        #expect(restored.keys() == SyncedFields(), "a lost Keychain is not a removal")
        restored.receive(keys: phone.sync.keys())
        #expect(pad.keychain.items[BrainSettings.apiKeyAccount] == "secret-a")
    }

    @Test func keysNeverLeaveTheKeychainForTheConfigOrDefaults() throws {
        let phone = Device(configured)
        phone.sync.setKey("secret-a", account: BrainSettings.apiKeyAccount)
        phone.sync.setKey("secret-s", account: BrainSettings.sonioxKeyAccount)
        let store = AppStore(voice: phone.sync)

        let config = store.exportConfig()
        #expect(Set((config.voice ?? SyncedFields()).fields.keys) == Set(VoiceSync.settingKeys))
        let exported = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        #expect(exported.contains("example.com"))
        let persisted = [VoiceSync.settingsStateKey, VoiceSync.keyMarksKey]
            .compactMap { phone.defaults.data(forKey: $0) }.map { String(decoding: $0, as: UTF8.self) }
        #expect(persisted.count == 2)
        for text in persisted + [exported] {
            #expect(!text.contains("secret-a"))
            #expect(!text.contains("secret-s"))
        }
    }

    @Test func readingRepliesIsOnUntilAnyDeviceTurnsItOff() {
        #expect(BrainSettings.readsReplies(nil))
        #expect(BrainSettings.readsReplies(""))
        #expect(BrainSettings.readsReplies("on"))
        #expect(!BrainSettings.readsReplies("off"))
        let phone = Device()
        let pad = Device()
        phone.defaults.set("off", forKey: BrainSettings.readRepliesKey)
        pad.sync.receive(settings: phone.sync.settings(now: later))
        #expect(!BrainSettings.readsReplies(pad.defaults.string(forKey: BrainSettings.readRepliesKey)))
    }
}
