import Combine
import Crypto
import Foundation
import HerdrKit
import KeyKit
import Models
import SSHKit
import UIKit

struct PendingRelayPairing: Equatable, Identifiable {
    var id: String { provision.url }
    let provision: PushRelayProvision
    let hostName: String
}

@MainActor
protocol RelayAutoPairing: AnyObject {
    var isConfigured: Bool { get }
    var configuredURL: String? { get }
    func proposePairing(_ provision: PushRelayProvision, hostName: String)
}

@MainActor
final class PushRelayClient: ObservableObject, RelayAutoPairing {
    static let shared = PushRelayClient()

    @Published private(set) var status: String?
    @Published private(set) var isWorking = false
    @Published private(set) var configuredURL: String?
    @Published private(set) var pendingPairing: PendingRelayPairing?

    private static let pairingAccount = "push-relay-pairing"
    private static let hostAccountPrefix = "push-relay-host-"
    private let defaults: UserDefaults
    private var deviceToken: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        configuredURL = defaults.string(forKey: AppSettings.pushRelayURLKey)
    }

    var isConfigured: Bool {
        defaults.string(forKey: AppSettings.pushRelayURLKey) != nil
            && PasswordVault.get(account: Self.pairingAccount) != nil
    }

    func proposePairing(_ provision: PushRelayProvision, hostName: String) {
        guard !isConfigured, pendingPairing == nil else { return }
        pendingPairing = PendingRelayPairing(provision: provision, hostName: hostName)
    }

    func confirmPairing(_ pending: PendingRelayPairing) async {
        if pendingPairing?.id == pending.id {
            pendingPairing = nil
        }
        do {
            try await configure(
                urlString: pending.provision.url, pairingSecret: pending.provision.pairingSecret,
                status: "Push relay configured from \(pending.hostName).")
        } catch {
            status = error.localizedDescription
        }
    }

    func dismissPendingPairing() {
        pendingPairing = nil
    }

    func hasInstalledPlugin(hostID: UUID) -> Bool {
        guard let endpoint = try? relayURL() else { return false }
        return PasswordVault.get(account: Self.hostAccount(hostID: hostID, endpoint: endpoint)) != nil
    }

    static func hostAccount(hostID: UUID, endpoint: URL) -> String {
        let origin = PushRelayProvision.origin(of: endpoint.absoluteString) ?? endpoint.absoluteString.lowercased()
        let digest = SHA256.hash(data: Data(origin.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(hostAccountPrefix)\(digest)-\(hostID.uuidString.lowercased())"
    }

    func startIfConfigured() {
        guard isConfigured else { return }
        registerWithAPNs()
    }

    func configure(urlString: String, pairingSecret newSecret: String, status savedStatus: String = "Push relay saved.")
        async throws
    {
        let url = try Self.validatedURL(urlString)
        let secret = newSecret.isEmpty ? PasswordVault.get(account: Self.pairingAccount) : newSecret
        guard let secret, secret.count >= 16 else { throw PushRelayError.invalidPairingSecret }
        defaults.set(url.absoluteString, forKey: AppSettings.pushRelayURLKey)
        configuredURL = url.absoluteString
        PasswordVault.set(secret, account: Self.pairingAccount)
        registerWithAPNs()
        if deviceToken != nil {
            try await updateDevice(enabled: defaults.bool(forKey: AppSettings.agentNotifyKey))
        }
        status = savedStatus
    }

    func notificationSettingChanged(_ enabled: Bool) async {
        guard isConfigured else { return }
        if enabled {
            registerWithAPNs()
        } else if deviceToken != nil {
            try? await updateDevice(enabled: false)
            UIApplication.shared.unregisterForRemoteNotifications()
        }
    }

    func receivedDeviceToken(_ data: Data) {
        deviceToken = data.map { String(format: "%02x", $0) }.joined()
        Task {
            do {
                let enabled = defaults.bool(forKey: AppSettings.agentNotifyKey)
                try await updateDevice(enabled: enabled)
                status = enabled ? "This iPhone is registered for agent alerts." : status
                if !enabled { UIApplication.shared.unregisterForRemoteNotifications() }
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func registrationFailed(_ error: Error) {
        status = "APNs registration failed: \(error.localizedDescription)"
    }

    func report(_ error: Error) {
        status = error.localizedDescription
    }

    func installPlugin(on host: HostConfig, store: AppStore) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let endpoint = try relayURL()
            let pairingSecret = try pairingSecret()
            let account = Self.hostAccount(hostID: host.id, endpoint: endpoint)
            let hostSecret = PasswordVault.get(account: account) ?? Self.makeSecret()
            let key = try store.key(for: host)
            let hops = try store.hops(for: host)
            let connection = SSHConnection(
                host: host,
                key: key,
                knownHosts: store.knownHosts,
                hops: hops,
                onUnknownHostKey: { await HostKeyApprovalCoordinator.shared.requestApproval($0) }
            )
            do {
                try await connection.connect()
                try await provisionHost(host, secret: hostSecret, endpoint: endpoint, pairingSecret: pairingSecret)
                for command in HerdrPushPlugin.installCommands(endpoint: endpoint, hostID: host.id, secret: hostSecret)
                {
                    _ = try await connection.exec(command)
                }
                let output = try await connection.exec(Herdr.listSessionsCommand())
                var sessions = ["default"]
                for session in Herdr.parseSessions(output).map(\.name) where !sessions.contains(session) {
                    sessions.append(session)
                }
                for session in sessions {
                    _ = try await connection.exec(HerdrPushPlugin.linkCommand(session: session))
                }
                await connection.disconnect()
            } catch {
                await connection.disconnect()
                throw error
            }
            PasswordVault.set(hostSecret, account: account)
            status = "Herdr push installed on \(host.name)."
        } catch {
            status = "\(host.name): \(error.localizedDescription)"
        }
    }

    private func registerWithAPNs() {
        #if !targetEnvironment(macCatalyst)
            UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    private func updateDevice(enabled: Bool) async throws {
        guard let deviceToken else { return }
        let request = try authorizedRequest(path: "v1/devices", method: enabled ? "POST" : "DELETE")
        try await send(request, body: ["token": deviceToken, "environment": Self.apnsEnvironment])
    }

    private func provisionHost(_ host: HostConfig, secret: String, endpoint: URL, pairingSecret: String) async throws {
        var request = URLRequest(url: endpoint.appending(path: "v1/hosts/\(host.id.uuidString.lowercased())"))
        request.httpMethod = "PUT"
        request.setValue("Bearer \(pairingSecret)", forHTTPHeaderField: "Authorization")
        try await send(request, body: ["name": host.name, "secret": secret])
    }

    private func authorizedRequest(path: String, method: String) throws -> URLRequest {
        var request = URLRequest(url: try relayURL().appending(path: path))
        request.httpMethod = method
        request.setValue("Bearer \(try pairingSecret())", forHTTPHeaderField: "Authorization")
        return request
    }

    private func send(_ request: URLRequest, body: [String: String]) async throws {
        var request = request
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            let message = (try? JSONDecoder().decode(RelayError.self, from: data).error) ?? "request failed"
            throw PushRelayError.server(message)
        }
    }

    private func relayURL() throws -> URL {
        guard let value = defaults.string(forKey: AppSettings.pushRelayURLKey) else {
            throw PushRelayError.notConfigured
        }
        return try Self.validatedURL(value)
    }

    private func pairingSecret() throws -> String {
        guard let value = PasswordVault.get(account: Self.pairingAccount) else {
            throw PushRelayError.notConfigured
        }
        return value
    }

    private static func validatedURL(_ value: String) throws -> URL {
        guard var components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
            components.scheme == "https", components.host != nil, components.user == nil, components.password == nil,
            components.query == nil, components.fragment == nil
        else { throw PushRelayError.invalidURL }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        guard let url = components.url else { throw PushRelayError.invalidURL }
        return url
    }

    private static func makeSecret() -> String {
        (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }

    private static var apnsEnvironment: String {
        #if DEBUG
            "sandbox"
        #else
            "production"
        #endif
    }
}

@MainActor
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PushRelayClient.shared.startIfConfigured()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRelayClient.shared.receivedDeviceToken(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushRelayClient.shared.registrationFailed(error)
    }
}

private struct RelayError: Decodable {
    var error: String
}

private enum PushRelayError: LocalizedError {
    case invalidURL
    case invalidPairingSecret
    case notConfigured
    case server(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Use an HTTPS Cloudflare Worker URL."
        case .invalidPairingSecret: "The pairing secret must be at least 16 characters."
        case .notConfigured: "Save the push relay URL and pairing secret first."
        case .server(let message): "Push relay: \(message)"
        }
    }
}
