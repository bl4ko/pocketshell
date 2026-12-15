import Crypto
import Foundation
import KeyKit
import Models
import SSHKit

private func appDataURL(_ filename: String) -> URL {
    let legacyDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("pocketshell", isDirectory: true)
    let directory =
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SnapshotStore.appGroup)
        ?? legacyDirectory
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(filename)
    let legacyURL = legacyDirectory.appendingPathComponent(filename)
    if directory != legacyDirectory, !FileManager.default.fileExists(atPath: url.path) {
        try? FileManager.default.copyItem(at: legacyURL, to: url)
    }
    return url
}

private func testConfig(_ key: String) -> ConfigExport? {
    guard ProcessInfo.processInfo.environment["PS_UI_TEST"] == "1",
        let encoded = ProcessInfo.processInfo.environment[key],
        let data = Data(base64Encoded: encoded)
    else { return nil }
    return try? JSONDecoder().decode(ConfigExport.self, from: data)
}

struct JSONStore<T: Codable> {
    let url: URL

    init(filename: String, directory: URL? = nil) {
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            url = directory.appendingPathComponent(filename)
        } else {
            url = appDataURL(filename)
        }
    }

    func load() -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func save(_ value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

@MainActor
struct CloudStorage {
    var get: (String) throws -> Data?
    var set: (Data, String) throws -> Void

    static let system = CloudStorage(
        get: { try SynchronizableStore.get(account: $0) },
        set: { try SynchronizableStore.set($0, account: $1) }
    )
}

private struct SyncedCredentials: Codable {
    var deviceKey: PortablePrivateKey?
    var importedKeys: [ImportedKey]
    var privateKeys: [String: PortablePrivateKey]
    var vncPasswords: [String: String]
    var voiceKeys: SyncedFields?
}

@MainActor
final class AppStore: ObservableObject {
    static let deviceKeyTag = "pocketshell-device-key"

    @Published var hosts: [HostConfig] { didSet { hostsStore.save(hosts); saveConfigToCloud() } }
    @Published var vncHosts: [VNCHostConfig] { didSet { vncHostsStore.save(vncHosts); saveConfigToCloud() } }
    @Published var snippets: [Snippet] { didSet { snippetsStore.save(snippets); saveConfigToCloud() } }
    @Published var toolbarKeys: [ToolbarKey] { didSet { toolbarStore.save(toolbarKeys); saveConfigToCloud() } }
    @Published var importedKeys: [ImportedKey] {
        didSet { importedKeysStore.save(importedKeys); saveCredentialsToCloud() }
    }
    @Published var savedTabs: [String: [TabRecord]] {
        didSet {
            markWorkspaceChanged(old: oldValue, new: savedTabs)
            savedTabsStore.save(savedTabs)
        }
    }
    @Published var sessionOrder: [String: [String]] {
        didSet {
            markWorkspaceChanged(old: oldValue, new: sessionOrder)
            sessionOrderStore.save(sessionOrder)
        }
    }
    @Published private(set) var configSyncError: String?

    let keyStore: DeviceKeyStore
    let knownHosts: KnownHostsStore
    let voice: VoiceSync

    private let keychain: Keychain
    private let cloudStorage: CloudStorage
    private let defaults: UserDefaults
    private let hostsStore: JSONStore<[HostConfig]>
    private let vncHostsStore: JSONStore<[VNCHostConfig]>
    private let snippetsStore: JSONStore<[Snippet]>
    private let toolbarStore: JSONStore<[ToolbarKey]>
    private let importedKeysStore: JSONStore<[ImportedKey]>
    private let savedTabsStore: JSONStore<[String: [TabRecord]]>
    private let sessionOrderStore: JSONStore<[String: [String]]>
    private let workspaceUpdatedAtStore: JSONStore<[String: Date]>
    private var workspaceUpdatedAt: [String: Date]
    private var applyingConfig = false
    private var applyingCredentials = false

    private static let cloudConfigAccount = "config-v1"
    private static let cloudCredentialsAccount = "credentials-v1"

    init(
        voice: VoiceSync = VoiceSync(),
        keychain: Keychain = .system,
        cloudStorage: CloudStorage = .system,
        defaults: UserDefaults = .standard,
        directory: URL? = nil
    ) {
        self.voice = voice
        self.keychain = keychain
        self.cloudStorage = cloudStorage
        self.defaults = defaults
        self.keyStore = DeviceKeyStore(keychain: keychain)
        self.hostsStore = JSONStore<[HostConfig]>(filename: "hosts.json", directory: directory)
        self.vncHostsStore = JSONStore<[VNCHostConfig]>(filename: "vnc-hosts.json", directory: directory)
        self.snippetsStore = JSONStore<[Snippet]>(filename: "snippets.json", directory: directory)
        self.toolbarStore = JSONStore<[ToolbarKey]>(filename: "toolbar.json", directory: directory)
        self.importedKeysStore = JSONStore<[ImportedKey]>(filename: "imported-keys.json", directory: directory)
        self.savedTabsStore = JSONStore<[String: [TabRecord]]>(filename: "tabs.json", directory: directory)
        self.sessionOrderStore = JSONStore<[String: [String]]>(filename: "session-order.json", directory: directory)
        self.workspaceUpdatedAtStore = JSONStore<[String: Date]>(
            filename: "workspace-updated-at.json", directory: directory)
        let localFixture = testConfig("PS_UI_TEST_LOCAL_CONFIG")
        hosts = localFixture?.hosts ?? hostsStore.load() ?? []
        vncHosts = localFixture?.vncHosts ?? vncHostsStore.load() ?? []
        snippets = localFixture?.snippets ?? snippetsStore.load() ?? []
        toolbarKeys = localFixture?.toolbarKeys ?? toolbarStore.load() ?? ToolbarKey.defaults
        importedKeys = importedKeysStore.load() ?? []
        let resetTabs = ProcessInfo.processInfo.environment["PS_UI_TEST_RESET_TABS"] == "1"
        savedTabs = resetTabs ? [:] : savedTabsStore.load() ?? [:]
        if resetTabs { savedTabsStore.save([:]) }
        sessionOrder = sessionOrderStore.load() ?? [:]
        workspaceUpdatedAt = workspaceUpdatedAtStore.load() ?? [:]
        let knownHostsURL =
            directory?.appendingPathComponent("known-hosts.json") ?? appDataURL("known-hosts.json")
        knownHosts = KnownHostsStore(fileURL: knownHostsURL)
        voice.onSettingsEdit = { [weak self] in self?.saveConfigToCloud() }
        voice.onKeysEdit = { [weak self] in self?.saveCredentialsToCloud() }
        if cloudSyncEnabled {
            refreshCloudConfig()
        }
    }

    private var cachedKey: DeviceKeyMaterial?

    func deviceKey() throws -> DeviceKeyMaterial {
        if let cachedKey { return cachedKey }
        let key: DeviceKeyMaterial
        if let injected = ProcessInfo.processInfo.environment["PS_TEST_KEY"],
            let raw = Data(base64Encoded: injected)
        {
            key = .software(try P256.Signing.PrivateKey(rawRepresentation: raw))
        } else {
            key = try keyStore.loadOrCreate(tag: Self.deviceKeyTag)
        }
        cachedKey = key
        return key
    }

    enum KeyResolutionError: LocalizedError {
        case missingImportedKey(String)

        var errorDescription: String? {
            switch self {
            case .missingImportedKey: "The SSH key configured for this host is not installed on this device."
            }
        }
    }

    func hops(for host: HostConfig) throws -> [SSHHop] {
        try HostConfig.jumpChain(to: host, in: hosts).map { bastion in
            SSHHop(host: bastion, key: try key(for: bastion))
        }
    }

    func key(for host: HostConfig) throws -> DeviceKeyMaterial {
        guard host.keyTag != Self.deviceKeyTag else { return try deviceKey() }
        if let imported = try keyStore.load(tag: host.keyTag) {
            return imported
        }
        throw KeyResolutionError.missingImportedKey(host.keyTag)
    }

    func importKey(name: String, privateKeyText: String, passphrase: String? = nil) throws -> ImportedKey {
        let material = try OpenSSHPrivateKey.parse(privateKeyText, passphrase: passphrase)
        let tag = "imported-\(UUID().uuidString)"
        try keyStore.saveImported(tag: tag, key: material)
        let key = ImportedKey(
            name: name,
            tag: tag,
            publicKeyLine: material.openSSHPublicKeyLine(comment: name)
        )
        importedKeys.append(key)
        return key
    }

    func deleteImportedKey(_ key: ImportedKey) {
        try? keyStore.delete(tag: key.tag)
        importedKeys.removeAll { $0.id == key.id }
    }

    func exportConfig() -> ConfigExport {
        ConfigExport(
            hosts: hosts,
            vncHosts: vncHosts,
            snippets: snippets,
            toolbarKeys: toolbarKeys,
            knownHosts: (try? knownHosts.entries()) ?? [:],
            workspace: localWorkspace,
            voice: voice.settings()
        )
    }

    func applyConfig(_ config: ConfigExport) {
        applyingConfig = true
        hosts = ConfigExport.mergeByID(existing: hosts, incoming: config.hosts)
        vncHosts = ConfigExport.mergeByID(existing: vncHosts, incoming: config.vncHosts)
        snippets = ConfigExport.mergeByID(existing: snippets, incoming: config.snippets)
        toolbarKeys = ConfigExport.mergeByID(existing: toolbarKeys, incoming: config.toolbarKeys)
        if let workspace = config.workspace {
            applyWorkspace(WorkspaceConfig.merged(local: localWorkspace, remote: workspace))
        }
        try? knownHosts.merge(config.knownHosts)
        applyingConfig = false
        voice.receive(settings: config.voice)
        saveConfigToCloud()
    }

    @discardableResult
    func importConfig(_ config: ConfigExport, options: ConfigImportOptions = .safeDefault) -> ConfigExport {
        let sanitized = config.sanitized(existingHosts: hosts, options: options)
        let previousVoiceOrigin = VoiceSync.origin(of: defaults.string(forKey: BrainSettings.baseURLKey))
        applyingConfig = true
        if !sanitized.hosts.isEmpty {
            hosts = ConfigExport.mergeByID(existing: hosts, incoming: sanitized.hosts)
        }
        if !sanitized.vncHosts.isEmpty {
            vncHosts = ConfigExport.mergeByID(existing: vncHosts, incoming: sanitized.vncHosts)
        }
        if !sanitized.snippets.isEmpty {
            snippets = ConfigExport.mergeByID(existing: snippets, incoming: sanitized.snippets)
        }
        if !sanitized.toolbarKeys.isEmpty {
            toolbarKeys = ConfigExport.mergeByID(existing: toolbarKeys, incoming: sanitized.toolbarKeys)
        }
        if options.includeKnownHosts, !sanitized.knownHosts.isEmpty {
            try? knownHosts.merge(sanitized.knownHosts)
        }
        applyingConfig = false
        if options.includeVoice, let importedVoice = sanitized.voice {
            voice.receive(settings: importedVoice)
            let newVoiceOrigin = VoiceSync.origin(of: defaults.string(forKey: BrainSettings.baseURLKey))
            if newVoiceOrigin != previousVoiceOrigin, newVoiceOrigin != nil {
                voice.clearLocalKey(account: BrainSettings.apiKeyAccount)
            }
        }
        saveConfigToCloud()
        return sanitized
    }

    func setCloudSyncEnabled(_ enabled: Bool) {
        lastSavedCloudConfig = nil
        guard enabled else { return }
        if let (config, _) = cloudConfig() {
            applyConfig(config)
        } else {
            saveConfigToCloud()
        }
        if credentialsSyncEnabled {
            setCredentialsSyncEnabled(true)
        }
    }

    func refreshCloudConfig() {
        if cloudSyncEnabled {
            receiveCloudConfig()
        }
        if credentialsSyncEnabled {
            receiveCloudCredentials()
        }
    }

    private var cloudSyncEnabled: Bool {
        testConfig("PS_UI_TEST_CLOUD_CONFIG") != nil
            || defaults.bool(forKey: AppSettings.iCloudSyncKey)
    }

    private var credentialsSyncEnabled: Bool {
        cloudSyncEnabled && defaults.bool(forKey: AppSettings.iCloudCredentialsSyncKey)
    }

    private func cloudConfig() -> (ConfigExport, Data?)? {
        if let fixture = testConfig("PS_UI_TEST_CLOUD_CONFIG") { return (fixture, nil) }
        do {
            guard let data = try cloudStorage.get(Self.cloudConfigAccount) else { return nil }
            configSyncError = nil
            return (try JSONDecoder().decode(ConfigExport.self, from: data), data)
        } catch {
            configSyncError = "iCloud Keychain sync failed: \(error.localizedDescription)"
            return nil
        }
    }

    private var lastSavedCloudConfig: Data?
    private var lastSavedCloudCredentials: Data?

    private func receiveCloudConfig() {
        guard cloudSyncEnabled, let (config, rawData) = cloudConfig() else { return }
        applyingConfig = true
        if hosts != config.hosts { hosts = config.hosts }
        if vncHosts != config.vncHosts { vncHosts = config.vncHosts }
        if snippets != config.snippets { snippets = config.snippets }
        if toolbarKeys != config.toolbarKeys { toolbarKeys = config.toolbarKeys }
        try? knownHosts.merge(config.knownHosts)
        lastSavedCloudConfig = rawData
        applyingConfig = false
        if voice.receive(settings: config.voice) {
            saveConfigToCloud()
        }
    }

    func saveConfigToCloud() {
        guard testConfig("PS_UI_TEST_CLOUD_CONFIG") == nil else { return }
        guard cloudSyncEnabled, !applyingConfig else { return }
        var config = exportConfig()
        config.workspace = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        guard data != lastSavedCloudConfig else { return }
        do {
            try cloudStorage.set(data, Self.cloudConfigAccount)
            lastSavedCloudConfig = data
            configSyncError = nil
        } catch {
            configSyncError = "iCloud Keychain sync failed: \(error.localizedDescription)"
        }
    }

    func tmuxSessions(for host: HostConfig) -> [String] {
        localWorkspace.tmuxSessions(hostID: host.id, configuredSession: host.tmuxSession)
    }

    private var localWorkspace: WorkspaceConfig {
        WorkspaceConfig(
            savedTabs: savedTabs,
            sessionOrder: sessionOrder,
            updatedAtByHost: workspaceUpdatedAt
        )
    }

    private func applyWorkspace(_ workspace: WorkspaceConfig) {
        workspaceUpdatedAt = workspace.updatedAtByHost ?? [:]
        workspaceUpdatedAtStore.save(workspaceUpdatedAt)
        savedTabs = workspace.savedTabs
        sessionOrder = workspace.sessionOrder
    }

    private func markWorkspaceChanged<T: Equatable>(old: [String: T], new: [String: T]) {
        guard !applyingConfig else { return }
        let changed = Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
        guard !changed.isEmpty else { return }
        let now = Date()
        for hostID in changed {
            workspaceUpdatedAt[hostID] = now
        }
        workspaceUpdatedAtStore.save(workspaceUpdatedAt)
    }

    func workspaceUpdatedAt(hostID: String) -> Date? {
        workspaceUpdatedAt[hostID]
    }

    func localWorkspace(hostID: String) -> HostWorkspace {
        HostWorkspace(
            tabs: savedTabs[hostID] ?? [],
            sessionOrder: sessionOrder[hostID] ?? [],
            updatedAt: workspaceUpdatedAt[hostID] ?? Date()
        )
    }

    func applyRemoteWorkspace(hostID: String, _ remote: HostWorkspace) {
        applyingConfig = true
        let tabs = TabRecord.preservingNames(local: savedTabs[hostID] ?? [], remote: remote.tabs)
        savedTabs[hostID] = tabs.isEmpty ? nil : tabs
        sessionOrder[hostID] = remote.sessionOrder.isEmpty ? nil : remote.sessionOrder
        applyingConfig = false
        workspaceUpdatedAt[hostID] = remote.updatedAt
        workspaceUpdatedAtStore.save(workspaceUpdatedAt)
    }

    func setCredentialsSyncEnabled(_ enabled: Bool) {
        lastSavedCloudCredentials = nil
        guard enabled, cloudSyncEnabled else { return }
        var credentials = localCredentials()
        let remote = cloudCredentials()?.0
        if let remote {
            credentials = mergedCredentials(local: credentials, remote: remote)
        }
        if credentials.deviceKey == nil {
            guard let deviceKey = createSharedDeviceKey() else { return }
            credentials.deviceKey = deviceKey
        }
        guard applyCredentials(credentials) else { return }
        voice.receive(keys: remote?.voiceKeys)
        saveCredentialsToCloud()
    }

    func saveCredentialsToCloud() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard credentialsSyncEnabled, !applyingCredentials,
            let data = try? encoder.encode(localCredentials())
        else { return }
        guard data != lastSavedCloudCredentials else { return }
        do {
            try cloudStorage.set(data, Self.cloudCredentialsAccount)
            lastSavedCloudCredentials = data
            configSyncError = nil
        } catch {
            configSyncError = "iCloud Keychain sync failed: \(error.localizedDescription)"
        }
    }

    private func cloudCredentials() -> (SyncedCredentials, Data)? {
        do {
            guard let data = try cloudStorage.get(Self.cloudCredentialsAccount) else { return nil }
            configSyncError = nil
            return (try JSONDecoder().decode(SyncedCredentials.self, from: data), data)
        } catch {
            configSyncError = "iCloud Keychain sync failed: \(error.localizedDescription)"
            return nil
        }
    }

    private func receiveCloudCredentials() {
        guard let (credentials, rawData) = cloudCredentials() else { return }
        applyCredentials(credentials)
        lastSavedCloudCredentials = rawData
        if voice.receive(keys: credentials.voiceKeys) {
            saveCredentialsToCloud()
        }
    }

    private func localCredentials() -> SyncedCredentials {
        let deviceKey = (try? keyStore.load(tag: Self.deviceKeyTag)).flatMap(PortablePrivateKey.init)
        let keys = importedKeys.reduce(into: [String: PortablePrivateKey]()) { result, key in
            guard let material = try? keyStore.load(tag: key.tag),
                let portable = PortablePrivateKey(material)
            else { return }
            result[key.tag] = portable
        }
        let passwords = vncHosts.reduce(into: [String: String]()) { result, host in
            let account = "vnc-\(host.id.uuidString)"
            if let password = PasswordVault.get(account: account, keychain: keychain) {
                result[account] = password
            }
        }
        return SyncedCredentials(
            deviceKey: deviceKey,
            importedKeys: importedKeys,
            privateKeys: keys,
            vncPasswords: passwords,
            voiceKeys: voice.keys()
        )
    }

    private func mergedCredentials(local: SyncedCredentials, remote: SyncedCredentials) -> SyncedCredentials {
        var privateKeys = local.privateKeys
        privateKeys.merge(remote.privateKeys) { _, remote in remote }
        var passwords = local.vncPasswords
        passwords.merge(remote.vncPasswords) { _, remote in remote }
        return SyncedCredentials(
            deviceKey: PortablePrivateKey.stablePreferred(local.deviceKey, remote.deviceKey),
            importedKeys: ConfigExport.mergeByID(existing: local.importedKeys, incoming: remote.importedKeys),
            privateKeys: privateKeys,
            vncPasswords: passwords
        )
    }

    @discardableResult
    private func applyCredentials(_ credentials: SyncedCredentials) -> Bool {
        applyingCredentials = true
        var deviceKeyRestored = true
        if let deviceKey = credentials.deviceKey {
            do {
                let material = try deviceKey.keyMaterial()
                if try keyStore.load(tag: Self.deviceKeyTag)?.publicKeyRawRepresentation
                    != material.publicKeyRawRepresentation
                {
                    try keyStore.saveImported(tag: Self.deviceKeyTag, key: material)
                }
                cachedKey = material
            } catch {
                configSyncError = "Couldn't restore synced device key: \(error.localizedDescription)"
                deviceKeyRestored = false
            }
        }
        let removedTags = Set(importedKeys.map(\.tag)).subtracting(credentials.importedKeys.map(\.tag))
        for tag in removedTags {
            try? keyStore.delete(tag: tag)
        }
        for (tag, key) in credentials.privateKeys {
            do {
                let material = try key.keyMaterial()
                if try keyStore.load(tag: tag)?.publicKeyRawRepresentation != material.publicKeyRawRepresentation {
                    try keyStore.saveImported(tag: tag, key: material)
                }
            } catch {
                configSyncError = "Couldn't restore synced SSH key: \(error.localizedDescription)"
            }
        }
        if importedKeys != credentials.importedKeys {
            importedKeys = credentials.importedKeys
        }
        for host in vncHosts {
            let account = "vnc-\(host.id.uuidString)"
            let existing = PasswordVault.get(account: account, keychain: keychain)
            if let password = credentials.vncPasswords[account] {
                if existing != password { PasswordVault.set(password, account: account, keychain: keychain) }
            } else if existing != nil {
                PasswordVault.delete(account: account, keychain: keychain)
            }
        }
        applyingCredentials = false
        return deviceKeyRestored
    }

    private func createSharedDeviceKey() -> PortablePrivateKey? {
        let material = DeviceKeyMaterial.software(P256.Signing.PrivateKey())
        guard let portable = PortablePrivateKey(material) else { return nil }
        do {
            try keyStore.saveImported(tag: Self.deviceKeyTag, key: material)
            cachedKey = material
            return portable
        } catch {
            configSyncError = "Couldn't create shared device key: \(error.localizedDescription)"
            return nil
        }
    }

    func setVNCPassword(_ password: String, for host: VNCHostConfig) {
        PasswordVault.set(password, account: "vnc-\(host.id.uuidString)", keychain: keychain)
        saveCredentialsToCloud()
    }

    func vncPassword(for host: VNCHostConfig) -> String {
        PasswordVault.get(account: "vnc-\(host.id.uuidString)", keychain: keychain) ?? ""
    }

    func deleteVNCHost(_ host: VNCHostConfig) {
        PasswordVault.delete(account: "vnc-\(host.id.uuidString)", keychain: keychain)
        vncHosts.removeAll { $0.id == host.id }
        saveCredentialsToCloud()
    }
}
