import Combine
import Foundation
import Models
import SSHKit
import Testing

@testable import pocketshell

@MainActor
final class FakeRelayPairing: RelayAutoPairing {
    var isConfigured = false
    var configuredURL: String?
    var proposed: [(PushRelayProvision, String)] = []

    func proposePairing(_ provision: PushRelayProvision, hostName: String) {
        proposed.append((provision, hostName))
    }
}

@MainActor
struct RelayAutoPairTests {
    let json = #"{"url":"https://relay.example.com/","pairingSecret":"0123456789abcdef"}"#

    func makeMonitor(
        relay: FakeRelayPairing, reply: @escaping @Sendable (String) -> String
    ) -> (SessionMonitor, FakeConnection) {
        let host = HostConfig(name: "box", hostname: "box", username: "u", keyTag: "k", tmuxSession: nil)
        let connection = FakeConnection { reply($0) }
        let store = AppStore()
        store.savedTabs = [:]
        store.hosts = [host]
        return (SessionMonitor(store: store, connector: { _ in connection }, relayPairing: relay), connection)
    }

    @Test func proposesPairingFromProvisionedHostOncePerLaunchWithoutAutoConfiguring() async {
        let relay = FakeRelayPairing()
        let payload = json
        let (monitor, connection) = makeMonitor(relay: relay) {
            $0 == PushRelayProvision.readCommand ? payload : ""
        }
        await monitor.pollOnce()
        await monitor.pollOnce()
        #expect(relay.proposed.count == 1)
        #expect(relay.proposed.first?.0.url == "https://relay.example.com")
        #expect(relay.proposed.first?.1 == "box")
        #expect(!relay.isConfigured)
        #expect(connection.commands.filter { $0 == PushRelayProvision.readCommand }.count == 1)
    }

    @Test func doesNotRetrySameURLFromAnotherHostAfterProposal() async {
        let relay = FakeRelayPairing()
        let payload = json
        let hosts = ["one", "two"].map {
            HostConfig(name: $0, hostname: $0, username: "u", keyTag: "k", tmuxSession: nil)
        }
        let connection = FakeConnection { $0 == PushRelayProvision.readCommand ? payload : "" }
        let store = AppStore()
        store.savedTabs = [:]
        store.hosts = [hosts[0]]
        let monitor = SessionMonitor(store: store, connector: { _ in connection }, relayPairing: relay)
        await monitor.pollOnce()
        store.hosts = [hosts[1]]
        await monitor.pollOnce()
        #expect(relay.proposed.count == 1)
    }

    @Test func leavesMatchingManualConfigurationAlone() async {
        let relay = FakeRelayPairing()
        relay.isConfigured = true
        relay.configuredURL = "https://relay.example.com"
        let payload = json
        let (monitor, _) = makeMonitor(relay: relay) { $0 == PushRelayProvision.readCommand ? payload : "" }
        await monitor.pollOnce()
        #expect(relay.proposed.isEmpty)
    }

    @Test func neverReplacesExistingConfigurationWithDifferentURL() async {
        let relay = FakeRelayPairing()
        relay.isConfigured = true
        relay.configuredURL = "https://old.example.com"
        let payload = json
        let (monitor, _) = makeMonitor(relay: relay) { $0 == PushRelayProvision.readCommand ? payload : "" }
        await monitor.pollOnce()
        #expect(relay.proposed.isEmpty)
    }

    @Test func ignoresMalformedFile() async {
        let relay = FakeRelayPairing()
        let (monitor, _) = makeMonitor(relay: relay) {
            $0 == PushRelayProvision.readCommand
                ? #"{"url":"http://x.example.com","pairingSecret":"0123456789abcdef"}"# : ""
        }
        await monitor.pollOnce()
        #expect(relay.proposed.isEmpty)
    }

    @Test func missingRelayFileIsProbedOnlyOnce() async {
        let relay = FakeRelayPairing()
        let host = HostConfig(name: "box", hostname: "box", username: "u", keyTag: "k", tmuxSession: nil)
        let connection = FakeConnection { command in
            if command == PushRelayProvision.readCommand {
                throw SSHError.commandFailed(exitStatus: 1)
            }
            return ""
        }
        let store = AppStore()
        store.savedTabs = [:]
        store.hosts = [host]
        let monitor = SessionMonitor(store: store, connector: { _ in connection }, relayPairing: relay)
        await monitor.pollOnce()
        await monitor.pollOnce()
        #expect(connection.commands.filter { $0 == PushRelayProvision.readCommand }.count == 1)
    }
}

@MainActor
struct PushRelayClientTests {
    @Test func configurePublishesNormalizedURL() async throws {
        let suite = "push-relay-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = PushRelayClient(defaults: defaults)
        var published: [String?] = []
        let subscription = client.$configuredURL.dropFirst().sink { published.append($0) }
        defer { subscription.cancel() }
        try await client.configure(urlString: "https://relay.example.com/", pairingSecret: "0123456789abcdef")
        #expect(client.configuredURL == "https://relay.example.com")
        #expect(published == ["https://relay.example.com"])
    }

    @Test func hostAccountIsScopedToRelayOrigin() throws {
        let hostID = UUID()
        let a = try #require(URL(string: "https://relay-a.example.com/v1"))
        let b = try #require(URL(string: "https://relay-b.example.com/v1"))
        let aSubpath = try #require(URL(string: "https://RELAY-A.example.com:443/other"))
        #expect(
            PushRelayClient.hostAccount(hostID: hostID, endpoint: a)
                != PushRelayClient.hostAccount(hostID: hostID, endpoint: b))
        #expect(
            PushRelayClient.hostAccount(hostID: hostID, endpoint: a)
                == PushRelayClient.hostAccount(hostID: hostID, endpoint: aSubpath))
    }

    @Test func confirmPairingSucceedsEvenAfterAlertDismissesPendingState() async {
        let suite = "push-relay-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = PushRelayClient(defaults: defaults)
        let provision = PushRelayProvision(
            url: "https://relay.example.com", pairingSecret: String(repeating: "a", count: 16))

        client.proposePairing(provision, hostName: "box")
        let captured = client.pendingPairing
        #expect(captured != nil)

        client.dismissPendingPairing()
        #expect(client.pendingPairing == nil)

        if let captured {
            await client.confirmPairing(captured)
        }
        #expect(client.configuredURL == "https://relay.example.com")
        #expect(client.status == "Push relay configured from box.")
    }
}

@MainActor
struct HostKeyApprovalCoordinatorTests {
    private func makeChallenge(hostName: String) -> HostKeyChallenge {
        HostKeyChallenge(
            hostID: UUID(),
            hostName: hostName,
            hostname: "\(hostName).example.com",
            port: 22,
            fingerprint: "SHA256:test-\(hostName)",
            keyType: "ssh-ed25519"
        )
    }

    @Test func staleResponseIDDoesNotRejectQueuedSecondChallenge() async {
        let coordinator = HostKeyApprovalCoordinator()
        let firstTask = Task { await coordinator.requestApproval(makeChallenge(hostName: "one")) }
        let secondTask = Task { await coordinator.requestApproval(makeChallenge(hostName: "two")) }

        while coordinator.pending == nil || coordinator.queuedCount < 1 { await Task.yield() }
        let first = coordinator.pending!
        #expect(first.challenge.hostName == "one")

        coordinator.respond(to: first.id, trust: true)
        coordinator.respond(to: first.id, trust: false)

        let second = coordinator.pending
        #expect(second != nil)
        #expect(second?.challenge.hostName == "two")

        if let second {
            coordinator.respond(to: second.id, trust: false)
        }
        #expect(await firstTask.value == true)
        #expect(await secondTask.value == false)
        #expect(coordinator.pending == nil)
    }

    @Test func presenterStackRoutesToTopmostSheetAndRestoresRoot() {
        let coordinator = HostKeyApprovalCoordinator()
        let rootID = UUID()
        let sheetID = UUID()

        coordinator.registerPresenter(rootID)
        #expect(coordinator.topPresenterID == rootID)

        coordinator.registerPresenter(sheetID)
        #expect(coordinator.topPresenterID == sheetID)

        coordinator.unregisterPresenter(sheetID)
        #expect(coordinator.topPresenterID == rootID)
    }
}
