import Foundation
import HerdrKit
import KeyKit
import Models
import MonitorKit
import ReconnectKit
import SSHKit
import TerminalUI
import TmuxKit

@MainActor
final class HostConnectionPoolHolder: ObservableObject {
    private var pool: SSHConnectionPool<SSHConnection>?

    func pool(host: HostConfig, key: DeviceKeyMaterial, knownHosts: KnownHostsStore, hops: [SSHHop])
        -> SSHConnectionPool<SSHConnection>
    {
        if let pool { return pool }
        let created = SSHConnectionPool<SSHConnection>(maxLeasesPerConnection: 4) {
            let connection = SSHConnection(
                host: host, key: key, knownHosts: knownHosts, hops: hops,
                onUnknownHostKey: { await HostKeyApprovalCoordinator.shared.requestApproval($0) })
            try await connection.connect()
            return connection
        }
        pool = created
        return created
    }

    func disconnectAll() async {
        guard let pool else { return }
        await pool.disconnectAll()
    }
}

@MainActor
final class ConnectionController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting
        case pickingSession(tmuxWindows: [TmuxWindow], herdrSessions: [HerdrSession])
        case noHerdrSessions
        case herdrUnavailable(String)
        case attached
        case reconnecting(String, retry: RetryCountdown? = nil)
        case failed(String)
        case exited
    }

    @Published var phase: Phase = .idle
    @Published var findVisible = false
    @Published var herdrSetupWarning: String?
    @Published private(set) var isUploadingFile = false
    @Published var composerVisible = false {
        didSet { if oldValue, !composerVisible { discardComposerDraft() } }
    }
    @Published var composerDraft = "" {
        didSet {
            guard composerDraft != oldValue else { return }
            defaults.set(composerDraft, forKey: Self.draftKey(host))
        }
    }
    var composerReplacesBox = false {
        didSet {
            guard composerReplacesBox != oldValue else { return }
            defaults.set(composerReplacesBox, forKey: Self.draftKey(host) + ".replacesBox")
        }
    }

    private static func draftKey(_ host: HostConfig) -> String {
        "pocketshell.composerDraft.\(host.id.uuidString)"
    }
    let bridge = TerminalBridge()
    let herdr: HerdrState
    var onExit: (() -> Void)?

    private let host: HostConfig
    private let key: DeviceKeyMaterial
    private let knownHosts: KnownHostsStore
    private let hops: [SSHHop]
    private let defaults: UserDefaults
    private weak var poolHolder: HostConnectionPoolHolder?
    private let sessionCache: HerdrSessionCache
    private let herdrOnly: Bool
    private var connection: SSHConnection?
    private var shell: ShellStream?
    private var machine = ReconnectMachine(baseDelay: .seconds(3), jitterFraction: 0.25)
    private(set) var lastErrorMessage: String?
    private var pathObserverID: UUID?
    private var probeTask: Task<Void, Never>?
    private enum PendingShell {
        case tmux(session: String, windowIndex: Int?, windowID: String?)
        case herdr(session: HerdrServer, workspaceID: String?)
        case plain(String?)
    }

    private var retryTask: Task<Void, Never>?
    private var herdrReattach: Task<Bool, Never>?
    private var pendingShell: PendingShell?
    private var cloneTag: String?
    private var shellGeneration = 0
    private var stopped = false
    private var writeAttempts = 0
    private var writeSuccesses = 0
    private var writeFailures = 0
    private var lastWriteAt: Date?
    private let setupError: String?

    init(
        host: HostConfig, key: DeviceKeyMaterial, knownHosts: KnownHostsStore, hops: [SSHHop] = [],
        defaults: UserDefaults = .standard, pool: HostConnectionPoolHolder? = nil,
        herdrSessions: HerdrSessionCache = HerdrSessionCache(), herdrOnly: Bool = false, setupError: String? = nil
    ) {
        self.host = host
        self.key = key
        self.knownHosts = knownHosts
        self.hops = hops
        self.defaults = defaults
        self.poolHolder = pool
        self.sessionCache = herdrSessions
        self.herdrOnly = herdrOnly
        self.setupError = setupError
        herdr = HerdrState(hostID: host.id)
        composerDraft = defaults.string(forKey: Self.draftKey(host)) ?? ""
        composerReplacesBox = defaults.bool(forKey: Self.draftKey(host) + ".replacesBox")
        composerVisible = !composerDraft.isEmpty
    }

    func start() async {
        if let setupError {
            phase = .failed(setupError)
            return
        }
        stopped = false
        _ = machine.handle(.userConnect)
        startPathMonitor()
        await establish(initial: true)
    }

    func stop() async {
        stopped = true
        retryTask?.cancel()
        probeTask?.cancel()
        probeTask = nil
        if let pathObserverID {
            PathMonitorHub.shared.unregister(pathObserverID)
            self.pathObserverID = nil
        }
        _ = machine.handle(.userDisconnect)
        if let session = herdrServer {
            await herdr.zoom.setFocusMode(false, session: session, exec: herdrZoomExec)
        }
        bridge.sendToHost = nil
        bridge.resizeHost = nil
        bridge.imagePaste = nil
        bridge.userInteracted = nil
        await shell?.close()
        if let connection {
            if let pool = poolHolder?.pool(host: host, key: key, knownHosts: knownHosts, hops: hops) {
                await pool.release(connection)
            } else {
                await connection.disconnect()
            }
        }
        connection = nil
        shell = nil
        phase = .idle
    }

    func selectHerdrSession(_ session: HerdrSession) async {
        pendingShell = .herdr(session: .local(session.name), workspaceID: nil)
        phase = .connecting
        await openShellAndPump()
    }

    func openPlainShell() async {
        pendingShell = .plain(host.onConnectCommand)
        phase = .connecting
        await openShellAndPump()
    }

    func sendText(_ text: String) {
        bridge.processOutgoing(Data(text.utf8))
    }

    func nudgeTmuxSizing() {
        guard phase == .attached, isTmuxAttached else { return }
        bridge.sendToHost?(Data("\u{1b}[I".utf8))
    }

    var isTmuxAttached: Bool {
        if case .tmux = pendingShell { return true }
        return false
    }

    var isHerdrAttached: Bool {
        if case .herdr = pendingShell { return true }
        return false
    }

    var isMultiplexerAttached: Bool { isTmuxAttached || isHerdrAttached }

    var herdrMachine: HerdrMachine? { herdrServer?.machine }

    /// The server on screen. `herdrTarget` is the one the tab belongs to.
    var herdrServer: HerdrServer? {
        guard let own = herdrTarget?.session else { return nil }
        return herdr.screen.machine.map(HerdrServer.machine) ?? own
    }

    var tmuxTarget: (session: String, windowIndex: Int?, windowID: String?)? {
        if case .tmux(let session, let windowIndex, let windowID) = pendingShell {
            return (session, windowIndex, windowID)
        }
        return nil
    }

    var tmuxCloneTarget: String? {
        guard let cloneTag, case .tmux(let session, _, _) = pendingShell else { return nil }
        return Tmux.cloneName(session: session, clientTag: cloneTag)
    }

    var herdrTarget: (session: HerdrServer, workspaceID: String?)? {
        if case .herdr(let session, let workspaceID) = pendingShell {
            return (session, workspaceID)
        }
        return nil
    }

    var diagnosticSummary: String {
        let phaseName: String
        switch phase {
        case .idle: phaseName = "idle"
        case .connecting: phaseName = "connecting"
        case .pickingSession(let windows, let sessions):
            phaseName = "picking-session(tmux=\(windows.count),herdr=\(sessions.count))"
        case .noHerdrSessions: phaseName = "no-herdr-sessions"
        case .herdrUnavailable: phaseName = "herdr-unavailable"
        case .attached: phaseName = "attached"
        case .reconnecting: phaseName = "reconnecting"
        case .failed: phaseName = "failed"
        case .exited: phaseName = "exited"
        }
        let lastInput = bridge.lastInputAt?.timeIntervalSince1970.description ?? "-"
        let lastWrite = lastWriteAt?.timeIntervalSince1970.description ?? "-"
        return
            "phase=\(phaseName) ssh=\(connection != nil) shell=\(shell != nil) outbound=\(bridge.sendToHost != nil) focus=\(bridge.isTerminalFocused) clone=\(cloneTag ?? "-") generation=\(shellGeneration) stopped=\(stopped) input=\(bridge.inputEvents)/\(bridge.inputBytes) lastInput=\(lastInput) writes=\(writeAttempts)/\(writeSuccesses)/\(writeFailures) lastWrite=\(lastWrite)"
    }

    func tmuxDiagnostics() async -> String {
        guard let connection else { return "unavailable: no SSH connection" }
        do {
            return try await connection.exec(Tmux.diagnosticsCommand())
        } catch {
            return "unavailable: tmux diagnostics failed"
        }
    }

    func preset(session: String, windowIndex: Int?, windowID: String? = nil) {
        pendingShell = .tmux(session: session, windowIndex: windowIndex, windowID: windowID)
    }

    func presetPlain() {
        pendingShell = .plain(host.onConnectCommand)
    }

    func presetPlain(directory: String) {
        let cd = "cd '\(directory.replacingOccurrences(of: "'", with: "'\\''"))'"
        pendingShell = .plain("\(cd) && " + (host.onConnectCommand ?? "exec \"${SHELL:-/bin/sh}\" -l"))
    }

    func presetHerdr(session: HerdrServer, workspaceID: String? = nil) {
        pendingShell = .herdr(session: session, workspaceID: workspaceID)
    }

    func jump(toSession session: String, windowIndex: Int? = nil, windowID: String? = nil) async {
        pendingShell = .tmux(session: session, windowIndex: windowIndex, windowID: windowID)
        phase = .connecting
        shellGeneration += 1
        let old = shell
        shell = nil
        await old?.close()
        await openShellAndPump()
    }

    func createTmuxSession(named name: String, directory: String? = nil) async throws {
        guard let connection else { throw SSHError.notConnected }
        _ = try await connection.exec(Tmux.newSessionCommand(name: name, directory: directory), timeout: 15)
    }

    func createTmuxWindow(in session: String) async throws {
        guard let connection else { throw SSHError.notConnected }
        _ = try await connection.exec(Tmux.newWindowCommand(session: session), timeout: 15)
    }

    func renameTmuxWindow(session: String, windowIndex: Int, name: String) async {
        guard let connection else { return }
        _ = try? await connection.exec(Tmux.renameWindowCommand(session: session, windowIndex: windowIndex, name: name))
    }

    func renameTmuxSession(from oldName: String, to newName: String) async -> Bool {
        guard let connection else { return false }
        guard (try? await connection.exec(Tmux.renameSessionCommand(from: oldName, to: newName))) != nil else {
            return false
        }
        sessionRenamed(from: oldName, to: newName)
        return true
    }

    func sessionRenamed(from oldName: String, to newName: String) {
        if case .tmux(let session, let windowIndex, let windowID) = pendingShell, session == oldName {
            pendingShell = .tmux(session: newName, windowIndex: windowIndex, windowID: windowID)
        }
    }

    func reorderTmuxWindows(session: String, indexes: [Int], fromOffset: Int, toOffset: Int) async {
        guard let connection,
            let command = Tmux.reorderWindowsCommand(
                session: session, indexes: indexes, fromOffset: fromOffset, toOffset: toOffset)
        else { return }
        _ = try? await connection.exec(command)
    }

    func killTmuxWindow(session: String, windowIndex: Int) async {
        guard let connection else { return }
        _ = try? await connection.exec(Tmux.killWindowCommand(session: session, windowIndex: windowIndex))
    }

    func killTmuxSession(named name: String) async {
        guard let connection else { return }
        _ = try? await connection.exec(Tmux.killSessionCommand(name: name))
    }

    func tmuxSessions() async -> [TmuxSession] {
        guard let connection else { return [] }
        let output = (try? await connection.exec(Tmux.listSessionsCommand(), timeout: 12)) ?? ""
        return Tmux.consolidateGroups(Tmux.parseSessions(output))
    }

    func herdrSessions(refresh: Bool = false) async -> [HerdrSession] {
        guard let connection else { return [] }
        do {
            return try await sessionCache.sessions(for: host, using: connection, policy: refresh ? .refresh : .open)
        } catch {
            return sessionCache.cached(for: host) ?? []
        }
    }

    func cachedHerdrSnapshot(maxAge: TimeInterval = 5) async -> HerdrSnapshot? {
        if let existing = herdr.snapshot, let updated = herdr.snapshotUpdatedAt,
            Date().timeIntervalSince(updated) < maxAge
        {
            return existing
        }
        return await currentHerdrSnapshot()
    }

    func currentHerdrSnapshot(force: Bool = false) async -> HerdrSnapshot? {
        guard let session = herdrServer else { return nil }
        let lastHash = force ? nil : (herdr.snapshot != nil ? herdr.snapshotHash : nil)
        let output = await herdr.screen.read(Herdr.deltaSnapshotCommand(session: session, lastHash: lastHash)) {
            [connection] in try? await connection?.exec($0, timeout: 12)
        }
        if herdr.screen.takeNeedsPrivateClient(), await reattachHerdr() { return nil }
        guard herdrServer?.key == session.key else {
            await followHerdrScreen(from: session)
            return await currentHerdrSnapshot(force: true)
        }
        guard let output, let delta = Herdr.parseDeltaSnapshot(output) else { return nil }
        let snapshot: HerdrSnapshot
        switch delta {
        case .unchanged:
            guard let cached = herdr.snapshot else { return nil }
            snapshot = cached
        case .updated(let fresh, let hash):
            snapshot = fresh
            herdr.snapshotHash = hash
        }
        herdr.snapshotUpdatedAt = Date()
        if case .herdr(let own, _) = pendingShell, own.key == session.key {
            pendingShell = .herdr(session: own, workspaceID: snapshot.focusedWorkspaceID)
        }
        if herdr.snapshot != snapshot { herdr.snapshot = snapshot }
        return snapshot
    }

    func unsentPrompt() async -> UnsentPrompt? {
        guard isHerdrAttached else {
            return UnsentPrompt.read(screenLines: bridge.promptLines(), columns: bridge.currentSize.cols)
        }
        guard let snapshot = await cachedHerdrSnapshot(),
            let paneID = snapshot.focusedPaneID ?? snapshot.agents.first(where: \.focused)?.paneID,
            let output = await herdrExec({ Herdr.paneReadCommand(session: $0, paneID: paneID) })
        else { return nil }
        return UnsentPrompt.read(screenLines: UnsentPrompt.plainLines(ansi: output))
    }

    func prefillComposer() async {
        let box = await unsentPrompt()
        let prefill = ComposerPrefill.resolve(draft: composerDraft, replacesBox: composerReplacesBox, box: box)
        if composerDraft != prefill.draft { composerDraft = prefill.draft }
        composerReplacesBox = prefill.replacesBox
    }

    private func discardComposerDraft() {
        composerDraft = ""
        composerReplacesBox = false
    }

    func sendComposer(_ text: String) async {
        var clear: [UInt8] = []
        if composerReplacesBox, let box = await unsentPrompt(), !box.isEmpty { clear = box.clearSequence }
        composerReplacesBox = false
        bridge.sendComposed(text, clearing: clear)
    }

    func createInHerdr(_ creation: HerdrCreation, onCreated: () -> Void) async -> String? {
        guard phase == .attached, let session = herdrServer, let connection else {
            return "PocketShell is not connected to Herdr."
        }
        let generation = shellGeneration
        var reserved: String?
        defer { if let reserved { herdr.startingAgents.remove(reserved) } }
        let result = await creation.run(
            session: session,
            reserveAgentName: { kind in
                let name = herdr.reserveAgentName(kind: kind)
                reserved = name
                return name
            },
            exec: { command in
                guard isCurrentShell(connection, generation: generation) else { return nil }
                return try? await connection.exec(command, timeout: 40)
            },
            onCreated: {
                onCreated()
                if isCurrentShell(connection, generation: generation) { await settleHerdrZoom() }
            })
        switch result {
        case .failed(let message): return message
        case .created(let warning):
            guard isCurrentShell(connection, generation: generation) else { return nil }
            if let warning { herdrSetupWarning = warning }
            return nil
        }
    }

    func herdrExec(_ command: (HerdrServer) -> String) async -> String? {
        guard let connection, let session = herdrServer else { return nil }
        return try? await connection.exec(command(session))
    }

    func herdrTabNames() async -> [String] {
        guard isHerdrAttached else { return [] }
        return await currentHerdrSnapshot()?.tabs?.map(\.label) ?? []
    }

    func focusHerdrTab(named spoken: String) async -> Bool {
        guard let snapshot = await currentHerdrSnapshot(), let session = herdrServer,
            let tab = Herdr.tab(matching: spoken, in: snapshot.tabs ?? [])
        else { return false }
        return await jumpHerdr(to: session, Herdr.focusTabCommand(session: session, tabID: tab.tabID)) == .shown
    }

    func focusHerdrAgentNeedingInput() async -> Bool {
        guard let snapshot = await currentHerdrSnapshot(), let session = herdrServer,
            let agent = Herdr.nextAgentNeedingInput(in: snapshot)
        else { return false }
        return await jumpHerdr(
            to: session, Herdr.focusAgentCommand(session: session, paneID: agent.paneID, tabID: agent.tabID)) == .shown
    }

    func agentProbe(expectedHerdrPaneID: String? = nil) async -> String? {
        guard let connection else { return nil }
        let root: String?
        switch pendingShell {
        case .tmux(let session, _, _):
            guard let cloneTag else { return nil }
            root = Tmux.panePIDCommand(target: Tmux.cloneName(session: session, clientTag: cloneTag))
        case .herdr:
            guard let pane = await currentHerdrSnapshot()?.focusedPaneID, let session = herdrServer,
                session.machine == nil
            else { return nil }
            if let expectedHerdrPaneID, pane != expectedHerdrPaneID { return nil }
            root = Herdr.paneShellPIDCommand(session: session, paneID: pane)
        case .plain, nil:
            root = nil
        }
        return try? await connection.exec(AgentPermissionSwitch.probeCommand(rootCommand: root))
    }

    func skipAgentPermissions(
        _ plan: AgentPermissionSwitch.Plan, expectedHerdrPaneID: String? = nil
    ) async -> AgentPermissionSwitch.Outcome {
        let bridge = bridge
        return await AgentPermissionSwitch.run(
            plan,
            io: .init(
                probe: { [weak self] in await self?.agentProbe(expectedHerdrPaneID: expectedHerdrPaneID) },
                send: { bridge.sendToHost?(Data($0.utf8)) },
                screen: { bridge.visibleText() },
                sleep: { try? await Task.sleep(for: $0) }
            ))
    }

    func tmuxWindows(session: String) async -> [TmuxWindow] {
        guard let connection else { return [] }
        let output = (try? await connection.exec(Tmux.listWindowsCommand(session: session))) ?? ""
        return Tmux.parseWindows(output)
    }

    func openSFTP() async throws -> SFTPSession {
        guard let connection else { throw SSHError.notConnected }
        return try await connection.openSFTP()
    }

    func forwardPort(remoteHost: String, remotePort: Int) async throws -> PortForwardHandle {
        guard let connection else { throw SSHError.notConnected }
        return try await connection.forwardPort(localPort: 0, remoteHost: remoteHost, remotePort: remotePort)
    }

    func currentTmuxWindowIndex() async -> Int? {
        guard let connection, let cloneTag,
            case .tmux(let session, _, _) = pendingShell
        else { return nil }
        let clone = Tmux.cloneName(session: session, clientTag: cloneTag)
        let output = (try? await connection.exec(Tmux.currentWindowCommand(clone: clone), timeout: 12)) ?? ""
        return Tmux.parseCurrentWindow(output)
    }

    func currentTmuxPaneMetadata() async -> TmuxPaneMetadata? {
        guard let connection, let cloneTag,
            case .tmux(let session, _, let windowID) = pendingShell
        else { return nil }
        guard
            let output = try? await connection.exec(
                Tmux.paneMetadataCommand(target: Tmux.cloneName(session: session, clientTag: cloneTag)), timeout: 10),
            let metadata = Tmux.parsePaneMetadata(output)
        else { return nil }
        pendingShell = .tmux(
            session: session, windowIndex: metadata.windowIndex, windowID: metadata.windowID ?? windowID)
        return metadata
    }

    func applyTmuxPaneMetadata(_ metadata: TmuxPaneMetadata) {
        guard case .tmux(let session, _, let windowID) = pendingShell else { return }
        pendingShell = .tmux(
            session: session, windowIndex: metadata.windowIndex, windowID: metadata.windowID ?? windowID)
    }

    func currentTmuxPaneSnapshot() async -> TmuxPaneSnapshot? {
        guard let connection, let cloneTag,
            case .tmux(let session, _, let windowID) = pendingShell
        else { return nil }
        guard
            let output = try? await connection.exec(
                Tmux.capturePaneSnapshotCommand(target: Tmux.cloneName(session: session, clientTag: cloneTag)))
        else { return nil }
        guard let snapshot = Tmux.parsePaneSnapshot(output) else { return nil }
        pendingShell = .tmux(
            session: session, windowIndex: snapshot.windowIndex, windowID: snapshot.windowID ?? windowID)
        return snapshot
    }

    func recentDirectories() async -> [RecentDirectory] {
        guard let connection else { return [] }
        let output = (try? await connection.exec(AgentHistory.recentDirectoriesCommand(), timeout: 12)) ?? ""
        return AgentHistory.parseRecentDirectories(output)
    }

    func createInDirectory(_ path: String) async throws -> (session: String, window: TmuxWindow?) {
        guard let connection else { throw SSHError.notConnected }
        guard let configured = host.tmuxSession else {
            let target = Tmux.directorySession(path)
            _ = try await connection.exec(target.command, timeout: 15)
            return (target.name, nil)
        }
        let session = Tmux.normalizedSessionName(configured)
        let output = try await connection.exec(Tmux.newWindowCommand(session: session, directory: path), timeout: 15)
        guard var window = Tmux.parseWindows(output).first else { throw CocoaError(.coderReadCorrupt) }
        window.name = (path as NSString).lastPathComponent
        return (session, window)
    }

    func run(_ command: String) async -> String? {
        guard let connection else { return nil }
        return try? await connection.exec(command)
    }

    func currentDirectory() async -> String? {
        guard let connection, let cloneTag, case .tmux(let session, _, _) = pendingShell else {
            return (try? await connection?.exec("pwd"))??.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let target = Tmux.cloneName(session: session, clientTag: cloneTag)
        let output = try? await connection.exec(Tmux.paneDirectoryCommand(target: target))
        let path = output?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (path?.isEmpty ?? true) ? nil : path
    }

    func dashboardItems(session: String) async -> [WindowDashboardItem] {
        guard let connection else { return [] }
        async let windowsTask =
            (try? await connection.exec(Tmux.listWindowsCommand(session: session), timeout: 12))
            ?? ""
        async let capturesTask =
            (try? await connection.exec(
                Tmux.capturePanesDeltaCommand(session: session, tailLines: 40), timeout: 12)) ?? ""
        async let viewedTask: Int? = tmuxTarget?.session == session ? await currentTmuxWindowIndex() : nil
        let (windowsOutput, capturesOutput, viewed) = await (windowsTask, capturesTask, viewedTask)
        let captures = Tmux.parsePaneCaptures(capturesOutput)
        var windows = Tmux.parseWindows(windowsOutput)
        if let viewed {
            windows = windows.map { window in
                var window = window
                window.active = window.index == viewed
                return window
            }
        }
        return windows.map { window in
            let text = captures[window.index] ?? ""
            let preview = Tmux.previewLines(text, count: 3)
            return WindowDashboardItem(
                window: window,
                preview: preview,
                status: AgentStatus.classify(text)
            )
        }
    }

    func appForegrounded() {
        if machine.handle(.appForegrounded) == .connect {
            retryTask?.cancel()
            Task { await reconnect() }
        } else if phase == .attached {
            probeConnectionLiveness()
            if let session = herdrServer,
                herdr.focusMode || !herdr.zoom.owned(session: session).isEmpty
            {
                Task { await settleHerdrZoom() }
            }
        }
    }

    private func probeConnectionLiveness() {
        guard !stopped, phase == .attached, probeTask == nil, let connection else { return }
        let generation = shellGeneration
        let pool = poolHolder?.pool(host: host, key: key, knownHosts: knownHosts, hops: hops)
        probeTask = Task { [weak self] in
            defer { self?.probeTask = nil }
            let alive: Bool
            do {
                if let pool {
                    alive = try await pool.probe(connection, timeout: 5)
                } else {
                    alive = try await connection.probeAlive(timeout: 5)
                }
            } catch is CancellationError {
                return
            } catch {
                alive = false
            }
            guard !alive, let self, !self.stopped, generation == self.shellGeneration else { return }
            if let pool {
                await pool.invalidate(connection)
            } else {
                await connection.disconnect()
            }
            self.bridge.sendToHost = nil
            self.applyAction(self.machine.handle(.connectionLost), message: "connection stalled")
        }
    }

    var canRetryNow: Bool {
        if case .waitingToReconnect = machine.state { return true }
        return false
    }

    private func establish(initial: Bool) async {
        phase = initial ? .connecting : phase
        let connection: SSHConnection
        let pool = poolHolder?.pool(host: host, key: key, knownHosts: knownHosts, hops: hops)
        do {
            if let pool {
                connection = try await pool.acquire()
            } else {
                let fresh = SSHConnection(
                    host: host, key: key, knownHosts: knownHosts, hops: hops,
                    onUnknownHostKey: { await HostKeyApprovalCoordinator.shared.requestApproval($0) })
                try await fresh.connect()
                connection = fresh
            }
            if stopped {
                if let pool {
                    await pool.release(connection)
                } else {
                    await connection.disconnect()
                }
                return
            }
            self.connection = connection
        } catch let error as SSHError {
            guard !stopped else { return }
            if case .hostKeyMismatch(let stored, let presented) = error {
                phase = .failed(
                    "HOST KEY CHANGED\nstored: \(stored)\npresented: \(presented)\nRemove host trust only if this is expected."
                )
                _ = machine.handle(.userDisconnect)
                return
            }
            if case .hostKeyUntrusted(let hostname, let port, let fingerprint) = error {
                phase = .failed(
                    "HOST KEY NOT TRUSTED\n\(hostname):\(port)\n\(fingerprint)"
                )
                _ = machine.handle(.userDisconnect)
                return
            }
            handleConnectFailure(humanize(error))
            return
        } catch {
            guard !stopped else { return }
            handleConnectFailure(humanize(error))
            return
        }

        let shouldCleanup: Bool
        if isTmuxAttached || (!herdrOnly && host.tmuxSession != nil) {
            if let pool {
                shouldCleanup = await pool.shouldCleanupClones()
            } else {
                shouldCleanup = true
            }
        } else {
            shouldCleanup = false
        }
        if shouldCleanup {
            Task { _ = try? await connection.exec(Tmux.cleanupClonesCommand(), timeout: 15) }
        }

        if pendingShell == nil {
            await listInitialSessions(connection: connection)
        } else {
            await openShellAndPump()
        }
    }

    private func humanize(_ error: Error) -> String {
        if let ssh = error as? SSHError {
            switch ssh {
            case .authenticationFailed:
                return "auth failed — selected SSH key authorized on host? (Keys screen)"
            case .connectionClosed:
                return "connection closed during handshake"
            case .notConnected:
                return "not connected"
            case .commandFailed(let status):
                return "command failed (exit \(status))"
            case .hostKeyMismatch:
                return "host key mismatch"
            case .hostKeyUntrusted:
                return "host key not trusted"
            }
        }
        let text = "\(error)"
        if text.localizedCaseInsensitiveContains("timeout") || text.localizedCaseInsensitiveContains("timed out") {
            return "timeout — host unreachable (VPN/VLAN? Local Network permission in iOS Settings > Privacy?)"
        }
        if text.localizedCaseInsensitiveContains("refused") {
            return "connection refused — sshd running on port \(host.port)?"
        }
        if text.localizedCaseInsensitiveContains("unreachable") || text.localizedCaseInsensitiveContains("route") {
            return "host unreachable — check network/VPN and Local Network permission"
        }
        return text
    }

    func retryHerdrDiscovery() async {
        guard !stopped, phase.herdrNotice != nil, let connection else { return }
        phase = .connecting
        await listInitialSessions(connection: connection, policy: .refresh)
    }

    private func listInitialSessions(connection: SSHConnection, policy: HerdrSessionCache.Policy = .open) async {
        if herdrOnly {
            do {
                let sessions = try await sessionCache.sessions(for: host, using: connection, policy: policy)
                guard !stopped, self.connection === connection else { return }
                guard let session = sessions.first(where: \.isDefault) ?? sessions.first else {
                    phase = .noHerdrSessions
                    return
                }
                await selectHerdrSession(session)
            } catch {
                guard !stopped, self.connection === connection else { return }
                if let failure = error as? SSHError, failure == .notConnected || failure == .connectionClosed {
                    handleConnectFailure(humanize(failure))
                } else if error is DecodingError {
                    phase = .herdrUnavailable("Herdr returned an unreadable session list.")
                } else {
                    phase = .herdrUnavailable("Could not list Herdr sessions. \(humanize(error))")
                }
            }
            return
        }
        async let listed = herdrSessions()
        var tmuxWindows: [TmuxWindow] = []
        if let session = host.tmuxSession,
            let output = try? await connection.exec(Tmux.listWindowsCommand(session: session), timeout: 12)
        {
            tmuxWindows = Tmux.parseWindows(output)
        }
        let sessions = await listed
        guard !stopped, self.connection === connection else { return }
        if tmuxWindows.isEmpty, sessions.isEmpty {
            await openPlainShell()
        } else {
            phase = .pickingSession(tmuxWindows: tmuxWindows, herdrSessions: sessions)
        }
    }

    private func openShellAndPump() async {
        guard let connection else { return }
        let size = bridge.currentSize
        let command: String?
        switch pendingShell {
        case .tmux(let session, let windowIndex, let windowID):
            let tag = String(UUID().uuidString.prefix(8)).lowercased()
            cloneTag = tag
            command = Tmux.attachCommand(
                session: session, windowIndex: windowIndex, windowID: windowID, clientTag: tag)
        case .herdr(let session, let workspaceID):
            cloneTag = nil
            if let local = session.localSession {
                guard await prepareHerdr(session: local, using: connection) else { return }
            }
            if let workspaceID {
                _ = try? await connection.exec(Herdr.focusWorkspaceCommand(session: session, workspaceID: workspaceID))
            }
            if let shown = herdrServer, shown.key != session.key {
                await herdr.zoom.release(session: shown, exec: herdrZoomExec)
            }
            await herdr.zoom.settle(session: session, exec: herdrZoomExec)
            command = herdr.screen.attachCommand(
                to: session, tag: String(UUID().uuidString.prefix(8)).lowercased())
            resetHerdrSnapshot()
        case .plain(let plain):
            cloneTag = nil
            command = plain
        case nil:
            cloneTag = nil
            command = nil
        }
        guard !stopped else { return }
        do {
            let shell = try await connection.openShell(
                command: command,
                cols: size.cols,
                rows: size.rows
            )
            self.shell = shell
            shellGeneration += 1
            let generation = shellGeneration
            bridge.sendToHost = { [weak self] data in
                self?.write(data, to: shell, generation: generation)
            }
            bridge.resizeHost = { cols, rows in
                Task { try? await shell.resize(cols, rows) }
            }
            bridge.imagePaste = { [weak self] images in
                Task { await self?.uploadPastedImages(images, connection: connection, generation: generation) }
            }
            bridge.userInteracted = { [weak self] in
                self?.nudgeTmuxSizing()
            }
            applyAction(machine.handle(.established))
            lastErrorMessage = nil
            phase = .attached
            Task { [weak self] in
                for await chunk in shell.output where self?.shellGeneration == generation {
                    self?.bridge.feed(chunk)
                }
                await self?.handleStreamEnded(generation: generation)
            }
        } catch {
            handleConnectFailure("\(error)")
        }
    }

    /// Replaces the client in this tab. A new one always starts on the tab's own server.
    func reattachHerdr() async -> Bool {
        if let herdrReattach { return await herdrReattach.value }
        let task = Task { await openFreshHerdrClient() }
        herdrReattach = task
        defer { herdrReattach = nil }
        return await task.value
    }

    private func openFreshHerdrClient() async -> Bool {
        guard !stopped, phase == .attached, case .herdr(let own, _) = pendingShell else { return false }
        shellGeneration += 1
        let old = shell
        shell = nil
        bridge.sendToHost = nil
        bridge.resizeHost = nil
        phase = .connecting
        await old?.close()
        guard !stopped else { return false }
        // The caller focused its target already: a workspace from before would undo that.
        pendingShell = .herdr(session: own, workspaceID: nil)
        await openShellAndPump()
        return phase == .attached
    }

    private func prepareHerdr(session: String, using connection: SSHConnection, mayUpdate: Bool = true) async -> Bool {
        async let client = (try? await connection.exec(Herdr.clientStatusCommand(session: .local(session)))) ?? ""
        async let server = (try? await connection.exec(Herdr.serverStatusCommand(session: .local(session)))) ?? ""
        switch await Herdr.compatibility(clientOutput: client, serverOutput: server, session: session) {
        case .compatible:
            return true
        case .liveHandoff(let command):
            do {
                _ = try await connection.exec(command)
                return true
            } catch {
                phase = .failed("Herdr could not hand off the outdated server: \(error)")
                return false
            }
        case .clientUpdateRequired(let serverVersion):
            if mayUpdate {
                do {
                    _ = try await connection.exec(Herdr.updateCommand())
                    return await prepareHerdr(session: session, using: connection, mayUpdate: false)
                } catch {
                    phase = .failed("Herdr could not update its client binary: \(error)")
                    return false
                }
            }
            phase = .failed(
                "Herdr \(serverVersion) is running, but PocketShell found an older Herdr binary on the host. Update that binary, then reconnect."
            )
            return false
        case .restartRequired(let command):
            phase = .failed(
                "Herdr's running server is outdated. Run `\(command)` on the host, then reconnect. Stopping it exits its pane processes."
            )
            return false
        }
    }

    private func write(_ data: Data, to shell: ShellStream, generation: Int) {
        writeAttempts += 1
        lastWriteAt = Date()
        Task { [weak self] in
            do {
                try await shell.write(data)
                guard let self, generation == self.shellGeneration else { return }
                self.writeSuccesses += 1
            } catch {
                guard let self, generation == self.shellGeneration, !self.stopped else { return }
                self.writeFailures += 1
                self.bridge.sendToHost = nil
                self.applyAction(self.machine.handle(.connectionLost), message: "terminal write failed")
            }
        }
    }

    private func isCurrentShell(_ connection: SSHConnection, generation: Int) -> Bool {
        !stopped && generation == shellGeneration && self.connection === connection && phase == .attached
    }

    private func uploadPastedImages(_ images: [Data], connection: SSHConnection, generation: Int) async {
        let current = { [weak self] in self?.isCurrentShell(connection, generation: generation) == true }
        var paths: [String] = []
        for image in images {
            await PastedImageUpload.run(
                image,
                exec: { _ = try await connection.exec($0) },
                isCurrent: current,
                paste: { paths.append($0) },
                fail: { error in bridge.feed(Data("\r\n[image paste failed: \(error)]\r\n".utf8)) }
            )
        }
        if current() { bridge.sendPastedImagePaths(paths) }
    }

    func attachFile(_ url: URL) async throws {
        guard let connection, phase == .attached, !isUploadingFile else { throw SSHError.notConnected }
        isUploadingFile = true
        defer { isUploadingFile = false }
        let generation = shellGeneration
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let path = try await connection.uploadFile(at: url)
        guard isCurrentShell(connection, generation: generation) else { throw SSHError.connectionClosed }
        bridge.sendPasted(RemoteFileUpload.quotedPath(path) + " ")
    }

    private func handleStreamEnded(generation: Int) async {
        guard !stopped, generation == shellGeneration else { return }
        if let connection, await connection.isConnected {
            if isMultiplexerAttached {
                applyAction(machine.handle(.connectionLost), message: "persistent session ended")
                return
            }
            phase = .exited
            onExit?()
            return
        }
        applyAction(machine.handle(.connectionLost))
    }

    private func handleConnectFailure(_ message: String) {
        guard !stopped else { return }
        applyAction(
            machine.handle(machine.state == .connected ? .connectionLost : .connectFailed), message: message)
    }

    private func applyAction(_ action: ReconnectMachine.Action, message: String = "connection lost") {
        switch action {
        case .scheduleRetry(let delay):
            lastErrorMessage = message
            let deadline = ContinuousClock.now + delay
            phase = .reconnecting(message, retry: RetryCountdown(deadline: deadline))
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(until: deadline, tolerance: .zero, clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.retryNow()
            }
        case .connect:
            Task { await reconnect() }
        case .cancelRetry:
            retryTask?.cancel()
        case .disconnect, .none:
            break
        }
    }

    func retryNow() {
        guard !stopped else { return }
        if machine.handle(.retryTimerFired) == .connect {
            retryTask?.cancel()
            Task { await reconnect() }
        }
    }

    private func reconnect() async {
        guard !stopped else { return }
        shellGeneration += 1
        let oldShell = shell
        shell = nil
        bridge.sendToHost = nil
        bridge.resizeHost = nil
        if let lastErrorMessage {
            phase = .reconnecting("reconnecting…\nlast error: \(lastErrorMessage)")
        } else {
            phase = .reconnecting("reconnecting…")
        }
        await oldShell?.close()
        if let connection {
            if let pool = poolHolder?.pool(host: host, key: key, knownHosts: knownHosts, hops: hops) {
                if await connection.isConnected {
                    await pool.release(connection)
                } else {
                    await pool.invalidate(connection)
                }
            } else {
                await connection.disconnect()
            }
            self.connection = nil
        }
        await establish(initial: false)
    }

    private func startPathMonitor() {
        guard pathObserverID == nil else { return }
        pathObserverID = PathMonitorHub.shared.register { [weak self] in
            guard let self, !self.stopped else { return }
            if self.machine.handle(.pathChanged) == .connect {
                self.retryTask?.cancel()
                Task { await self.reconnect() }
            } else if self.phase == .attached {
                self.probeConnectionLiveness()
            }
        }
    }
}
