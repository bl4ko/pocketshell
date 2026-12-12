import Foundation
import KeyKit
import Models
import Security
import Testing

@testable import pocketshell

@MainActor
struct AppStoreCloudSyncTests {
    private final class InMemoryKeychain: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: Data] = [:]

        var keychain: Keychain {
            Keychain(
                add: { [self] query in
                    lock.withLock {
                        let key = Self.key(query)
                        guard items[key] == nil else { return errSecDuplicateItem }
                        items[key] = query[kSecValueData as String] as? Data
                        return errSecSuccess
                    }
                },
                copy: { [self] query in
                    lock.withLock {
                        guard let data = items[Self.key(query)] else { return (errSecItemNotFound, nil) }
                        return (errSecSuccess, query[kSecReturnData as String] as? Bool == true ? data as CFData : nil)
                    }
                },
                delete: { [self] query in
                    lock.withLock {
                        items.removeValue(forKey: Self.key(query)) == nil ? errSecItemNotFound : errSecSuccess
                    }
                }
            )
        }

        private static func key(_ query: [String: Any]) -> String {
            let service = query[kSecAttrService as String] as? String ?? ""
            let account = query[kSecAttrAccount as String] as? String ?? ""
            return "\(service)\n\(account)"
        }
    }

    @MainActor
    private final class FakeCloud {
        var data: [String: Data] = [:]
        var writes: [String: Int] = [:]

        var storage: CloudStorage {
            CloudStorage(
                get: { [self] account in data[account] },
                set: { [self] value, account in
                    data[account] = value
                    writes[account, default: 0] += 1
                }
            )
        }
    }

    @MainActor
    private func makeDevice(cloud: FakeCloud, credentialsSync: Bool = false) -> (
        store: AppStore, cleanup: () -> Void
    ) {
        let suite = "appstore-sync-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: AppSettings.iCloudSyncKey)
        defaults.set(credentialsSync, forKey: AppSettings.iCloudCredentialsSyncKey)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        var voiceVaultItems: [String: String] = [:]
        let voice = VoiceSync(
            defaults: defaults,
            vault: VoiceSync.Vault(
                get: { voiceVaultItems[$0] },
                set: { voiceVaultItems[$1] = $0 },
                delete: { voiceVaultItems[$0] = nil }
            )
        )
        let store = AppStore(
            voice: voice,
            keychain: InMemoryKeychain().keychain,
            cloudStorage: cloud.storage,
            defaults: defaults,
            directory: dir
        )
        return (
            store,
            {
                UserDefaults.standard.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: dir)
            }
        )
    }

    @Test func receiveCloudConfigAllowsRevertingToPreviousState() {
        let cloud = FakeCloud()
        let deviceA = makeDevice(cloud: cloud)
        defer { deviceA.cleanup() }
        let deviceB = makeDevice(cloud: cloud)
        defer { deviceB.cleanup() }

        let s1 = Snippet(name: "s1", command: "echo 1")
        let s2 = Snippet(name: "s2", command: "echo 2")

        deviceA.store.snippets = [s1]
        let writesAfterA = cloud.writes["config-v1", default: 0]
        #expect(writesAfterA == 1)
        deviceA.store.saveConfigToCloud()
        #expect(cloud.writes["config-v1", default: 0] == 1)

        deviceB.store.refreshCloudConfig()
        #expect(deviceB.store.snippets == [s1])
        deviceB.store.snippets = [s1, s2]
        #expect(cloud.writes["config-v1", default: 0] == 2)

        deviceA.store.refreshCloudConfig()
        #expect(deviceA.store.snippets == [s1, s2])
        #expect(cloud.writes["config-v1", default: 0] == 2)

        deviceA.store.snippets = [s1]
        #expect(cloud.writes["config-v1", default: 0] == 3)

        deviceA.store.refreshCloudConfig()
        #expect(deviceA.store.snippets == [s1])
        deviceB.store.refreshCloudConfig()
        #expect(deviceB.store.snippets == [s1])
    }

    @Test func receiveCloudCredentialsAllowsRevertingToPreviousState() {
        let cloud = FakeCloud()
        let deviceA = makeDevice(cloud: cloud, credentialsSync: true)
        defer { deviceA.cleanup() }
        let deviceB = makeDevice(cloud: cloud, credentialsSync: true)
        defer { deviceB.cleanup() }

        let host = VNCHostConfig(name: "mac", hostname: "127.0.0.1", port: 5900, username: "u")
        deviceA.store.vncHosts = [host]
        deviceB.store.refreshCloudConfig()

        deviceA.store.setVNCPassword("p1", for: host)
        #expect(cloud.writes["credentials-v1", default: 0] == 1)
        deviceA.store.saveCredentialsToCloud()
        #expect(cloud.writes["credentials-v1", default: 0] == 1)

        deviceB.store.refreshCloudConfig()
        #expect(deviceB.store.vncPassword(for: host) == "p1")
        deviceB.store.setVNCPassword("p2", for: host)
        #expect(cloud.writes["credentials-v1", default: 0] == 2)

        deviceA.store.refreshCloudConfig()
        #expect(deviceA.store.vncPassword(for: host) == "p2")
        #expect(cloud.writes["credentials-v1", default: 0] == 2)

        deviceA.store.setVNCPassword("p1", for: host)
        #expect(cloud.writes["credentials-v1", default: 0] == 3)

        deviceA.store.refreshCloudConfig()
        #expect(deviceA.store.vncPassword(for: host) == "p1")
        deviceB.store.refreshCloudConfig()
        #expect(deviceB.store.vncPassword(for: host) == "p1")
    }
}
