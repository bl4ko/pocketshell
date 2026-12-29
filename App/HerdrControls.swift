import Foundation
import HerdrKit
import Models
import SSHKit

@MainActor
final class HerdrState: ObservableObject {
    @Published var snapshot: HerdrSnapshot?
    @Published var others: HerdrFleet.Others?
    let zoom: HerdrZoomKeeper
    let screen = HerdrScreen()
    var collapsedSidebarKeys: [UInt8]?
    var othersInFlight: Set<String> = []
    var scrollLines: Int?
    var switcherOpen = false
    var snapshotHash: String?
    var snapshotUpdatedAt: Date?
    var cachedConfig: String?
    var othersMachines: [HerdrMachine]?
    var othersMachinesAt: Date?
    var othersHashes: [String: String] = [:]
    var startingAgents: Set<String> = []

    init(hostID: UUID) {
        zoom = HerdrZoomKeeper(ledgerKey: "pocketshell.herdrZoomed.\(hostID.uuidString)")
    }

    var focusMode: Bool { zoom.focusMode }

    func reserveAgentName(kind: String) -> String {
        let taken = snapshot?.agents.compactMap(\.name) ?? []
        let name = Herdr.agentName(kind: kind, taken: taken + startingAgents)
        startingAgents.insert(name)
        return name
    }
}

extension ConnectionController {
    /// Focuses something on `target` and leaves this tab showing it. Says when the target needs a tab of its own.
    func jumpHerdr(to target: HerdrServer, _ command: String) async -> HerdrScreen.Jump {
        let before = herdrServer
        let result = await herdr.screen.jump(
            to: target, command, exec: { [weak self] in await self?.run($0) },
            reattach: { [weak self] in await self?.reattachHerdr() ?? false })
        if let before { await followHerdrScreen(from: before) }
        if result == .shown { await settleHerdrZoom() }
        return result
    }

    /// A tab that is not connected yet starts on its own server anyway.
    func showOwnHerdr() async -> Bool {
        guard phase == .attached, let own = herdrTarget?.session else { return true }
        return await jumpOwnHerdr(own, ":")
    }

    func focusHerdrWorkspace(_ workspaceID: String) async {
        guard let own = herdrTarget?.session else { return }
        guard phase == .attached else { return presetHerdr(session: own, workspaceID: workspaceID) }
        _ = await jumpOwnHerdr(own, Herdr.focusWorkspaceCommand(session: own, workspaceID: workspaceID))
    }

    func focusOwnHerdrPane(_ paneID: String) async -> Bool {
        guard await showOwnHerdr(), let own = herdrTarget?.session, let snapshot = await currentHerdrSnapshot()
        else { return false }
        return await jumpHerdr(to: own, Herdr.focusCommand(session: own, paneID: paneID, in: snapshot)) == .shown
    }

    private func jumpOwnHerdr(_ own: HerdrServer, _ command: String) async -> Bool {
        guard case .failed(let message) = await jumpHerdr(to: own, command) else { return true }
        herdrSetupWarning = message
        return false
    }

    /// The client moved to another machine: what PocketShell zoomed on the old one must not stay zoomed.
    func followHerdrScreen(from old: HerdrServer) async {
        guard let shown = herdrServer, shown.key != old.key else { return }
        resetHerdrSnapshot()
        if !herdr.zoom.owned(session: old).isEmpty {
            await herdr.zoom.release(session: old, exec: herdrZoomExec)
        }
        await herdr.zoom.settle(session: shown, exec: herdrZoomExec)
    }

    func resetHerdrSnapshot() {
        herdr.snapshot = nil
        herdr.snapshotHash = nil
        herdr.snapshotUpdatedAt = nil
    }

    func setHerdrFocusMode(_ on: Bool) async {
        if let session = herdrServer {
            await herdr.zoom.setFocusMode(on, session: session, exec: herdrZoomExec)
        }
        if on {
            _ = await currentHerdrSnapshot()
            await collapseHerdrSidebar()
            return
        }
        if let keys = herdr.collapsedSidebarKeys {
            herdr.collapsedSidebarKeys = nil
            if !Herdr.sidebarExpanded(screen: bridge.visibleText()) {
                bridge.sendToHost?(Data(keys))
            }
        }
        _ = await currentHerdrSnapshot()
    }

    func herdrAction(_ command: (HerdrServer) -> String) async -> String? {
        guard let output = await herdrExec(command) else { return "PocketShell is not connected to Herdr." }
        _ = await currentHerdrSnapshot()
        if case .failed(_, let message) = Herdr.parseActionResult(output) { return message }
        return nil
    }

    func settleHerdrZoom() async {
        let fresh = await currentHerdrSnapshot()
        if let session = herdrServer {
            await herdr.zoom.settle(session: session, snapshot: fresh, exec: herdrZoomExec)
        }
        if herdr.focusMode {
            _ = await currentHerdrSnapshot()
        }
    }

    func releaseHerdrZoomInBackground() {
        guard let session = herdrServer, !herdr.zoom.owned(session: session).isEmpty else { return }
        let keepAlive = BackgroundKeepAlive()
        keepAlive.begin()
        Task {
            await herdr.zoom.release(session: session, exec: herdrZoomExec)
            keepAlive.end()
        }
    }

    func refreshHerdrOthers(local: HerdrServer) async {
        guard let current = herdrServer, ProcessInfo.processInfo.environment["PS_UI_TEST"] != "1" else {
            return
        }
        let exec: @Sendable (String) async -> String? = { [weak self] command in
            await self?.runHerdrBounded(command)
        }
        let now = Date()
        let cachedMachines: [HerdrMachine]?
        if let machines = herdr.othersMachines, let at = herdr.othersMachinesAt, now.timeIntervalSince(at) < 60 {
            cachedMachines = machines
        } else {
            cachedMachines = nil
        }
        let result = await HerdrFleet.loadOthersDelta(
            local: local,
            current: current,
            cachedMachines: cachedMachines,
            previous: herdr.others,
            hashes: herdr.othersHashes,
            exec: exec
        )
        if cachedMachines == nil {
            herdr.othersMachines = result.others.machines
            herdr.othersMachinesAt = now
        }
        herdr.othersHashes = result.hashes
        if herdr.others != result.others { herdr.others = result.others }
    }

    private func runHerdrBounded(_ command: String) async -> String? {
        guard herdr.othersInFlight.insert(command).inserted else { return nil }
        defer { herdr.othersInFlight.remove(command) }
        return try? await withDeadline(seconds: 8) { [weak self] in
            await self?.run(command)
        }
    }

    var herdrZoomExec: HerdrZoomKeeper.Exec {
        { [weak self] command in await self?.run(command) }
    }

    private func collapseHerdrSidebar() async {
        guard herdr.collapsedSidebarKeys == nil, Herdr.sidebarExpanded(screen: bridge.visibleText()) else { return }
        let config: String
        if let cached = herdr.cachedConfig {
            config = cached
        } else if let fetched = await herdrExec({ _ in Herdr.configCommand() }) {
            herdr.cachedConfig = fetched
            config = fetched
        } else {
            return
        }
        guard let keys = Herdr.sidebarToggleKeys(config: config) else { return }
        bridge.sendToHost?(Data(keys))
        herdr.collapsedSidebarKeys = keys
    }
}
