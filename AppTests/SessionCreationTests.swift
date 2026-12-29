import Foundation
import HerdrKit
import KeyKit
import Models
import SSHKit
import Testing

@testable import pocketshell

@MainActor
struct SessionCreationTests {
    @Test(.timeLimit(.minutes(1)))
    func slowSessionDoesNotBlockOtherPreviewsOrQueueEverySession() async {
        let slow = Gate()
        var delivered: [String] = []
        var started = 0
        let task = Task {
            await WindowDashboardItem.load(
                ["slow", "one", "two", "three"],
                using: { name in
                    started += 1
                    #expect(started - delivered.count <= 2)
                    if name == "slow" { await slow.wait() }
                    return []
                }, receive: { name, _ in delivered.append(name) })
        }
        #expect(await waitUntil { delivered.count == 3 })
        #expect(delivered == ["one", "two", "three"])
        await slow.open()
        await task.value
        #expect(delivered.last == "slow")
    }

    @Test func pendingAgentNamesStayReservedUntilStartFinishes() {
        let state = HerdrState(hostID: UUID())
        let first = state.reserveAgentName(kind: "codex")
        #expect(first == "codex")
        #expect(state.reserveAgentName(kind: "codex") == "codex-2")
        state.startingAgents.remove(first)
        #expect(state.reserveAgentName(kind: "codex") == "codex")
    }

    @Test func aWorkspacePickedBeforeTheTabIsConnectedIsKeptForTheAttach() async {
        let controller = ConnectionController(
            host: HostConfig(name: "box", hostname: "box.example", username: "me", keyTag: "k"),
            key: .software(.init()),
            knownHosts: KnownHostsStore(fileURL: URL(filePath: "/dev/null")))
        controller.presetHerdr(session: "default", workspaceID: "w1")
        await controller.focusHerdrWorkspace("w2")
        #expect(controller.herdrTarget?.workspaceID == "w2")
        #expect(controller.herdrSetupWarning == nil)
    }

    @Test func sessionPickerLoadsWhenTheConnectionBecomesReady() {
        typealias Phase = ConnectionController.Phase
        #expect(!Phase.connecting.canListSessions)
        #expect(!Phase.failed("offline").canListSessions)
        #expect(!Phase.reconnecting("retrying").canListSessions)
        #expect(Phase.pickingSession(tmuxWindows: [], herdrSessions: []).canListSessions)
        #expect(Phase.attached.canListSessions)
    }

    @Test func emptyHerdrListIsNotShownAsAFailure() {
        typealias Phase = ConnectionController.Phase
        #expect(Phase.noHerdrSessions.indicatorColor == PocketshellTheme.faint)
        #expect(Phase.noHerdrSessions.connectionLabel == "no Herdr sessions")
        #expect(Phase.noHerdrSessions.herdrNotice == "This host has no Herdr sessions.")
        for failure in [Phase.failed("auth failed"), .herdrUnavailable("unreadable"), .exited] {
            #expect(failure.indicatorColor == .red)
        }
        #expect(Phase.failed("auth failed").connectionLabel == "disconnected")
        #expect(Phase.herdrUnavailable("unreadable").connectionLabel == "Herdr unavailable")
        #expect(Phase.reconnecting("connection refused").indicatorColor == PocketshellTheme.busy)
    }
}
