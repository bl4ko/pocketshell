import BackgroundTasks
import Foundation
import HerdrKit
import KeyKit
import Models
import MonitorKit
import SSHKit
import TmuxKit
import UserNotifications
import WidgetKit

struct SessionTarget: Equatable, Decodable {
    var hostID: UUID
    var session: String?
    var windowIndex: Int?
    var windowID: String?
    var backend: String?
    var workspaceID: String?
    var paneID: String?

    init(hostID: UUID, route: PushRoute) {
        self.hostID = hostID
        session = route.session
        windowIndex = route.windowIndex
        windowID = route.windowID
        backend = route.backend
        workspaceID = route.workspaceID
        paneID = route.paneID
    }
}

@MainActor
final class NotificationRouter: ObservableObject {
    static let shared = NotificationRouter()
    @Published var pending: SessionTarget?
    @Published var hostsListRequest = 0
    var visibleWindowKey: String?

    func open(_ route: PushRoute) {
        if let host = route.host {
            pending = SessionTarget(hostID: host.id, route: route)
        } else {
            hostsListRequest += 1
        }
    }

    static func presentationOptions(
        _ info: [AnyHashable: Any],
        hosts: [HostConfig],
        visibleKey: String?
    ) -> UNNotificationPresentationOptions {
        if let visibleKey, PushRoute.resolve(info, hosts: hosts).visibleWindowKey == visibleKey { return [] }
        return [.banner, .sound, .list]
    }
}

final class ForegroundNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = ForegroundNotificationDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        nonisolated(unsafe) let info = notification.request.content.userInfo
        nonisolated(unsafe) let completion = completionHandler
        Task { @MainActor in
            completion(
                NotificationRouter.presentationOptions(
                    info,
                    hosts: ApprovalService.shared.store?.hosts ?? [],
                    visibleKey: NotificationRouter.shared.visibleWindowKey
                ))
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        nonisolated(unsafe) let info = response.notification.request.content.userInfo
        nonisolated(unsafe) let completion = completionHandler
        let action = response.actionIdentifier
        Task { @MainActor in
            defer { completion() }
            let route = PushRoute.resolve(info, hosts: ApprovalService.shared.store?.hosts ?? [])
            if let host = route.host, let choice = AgentApproval.Choice(rawValue: action) {
                await ApprovalService.shared.respond(to: SessionTarget(hostID: host.id, route: route), choice: choice)
            } else {
                NotificationRouter.shared.open(route)
            }
        }
    }
}

protocol MonitorConnection: Sendable {
    var isConnected: Bool { get async }
    func exec(_ command: String) async throws -> String
    func disconnect() async
}

extension SSHConnection: MonitorConnection {}

@MainActor
final class SessionMonitor: ObservableObject {
    typealias Connector = @MainActor (HostConfig) async -> (any MonitorConnection)?

    static let refreshTaskID = "com.bl4ko.pocketshell.refresh"

    @Published private(set) var snapshot: SessionSnapshot?
    private(set) var unseenFinished: Set<String> = [] {
        willSet { if newValue != unseenFinished { objectWillChange.send() } }
    }
    var visibleWindowKey: String? {
        didSet { NotificationRouter.shared.visibleWindowKey = visibleWindowKey }
    }

    private let store: AppStore
    private var tracker = AgentActivityTracker()
    private var pollTask: Task<Void, Never>?
    private var connections: [UUID: any MonitorConnection] = [:]
    private let connector: Connector
    private var hookPush = HookPushCache()
    private var relayProbe = HookPushCache()
    private var herdrProbe = HookPushCache(ttl: 300)
    private var relayAttempted: Set<String> = []
    private let relayPairing: any RelayAutoPairing
    private let defaults: UserDefaults
    private let clock: () -> Date
    private let snapshotHeartbeatInterval: TimeInterval
    private var notifiedAt: [String: Date] = [:]
    private var backoff = HostBackoff<UUID>()
    private var lastHerdrStatus: [String: HerdrAgentStatus] = [:]
    private var tmuxCaptureCache: [String: (captures: [Int: String], hashes: [Int: String])] = [:]
    private var herdrSnapshotCache: [String: (snapshot: HerdrSnapshot, hash: String?)] = [:]
    private var workspaceCache: [UUID: (workspace: HostWorkspace, hash: String)] = [:]
    private var lastSnapshotSavedAt: Date?
    private var backgroundRefreshTask: BGAppRefreshTask?
    private var backgroundRefreshWork: Task<Void, Never>?

    init(
        store: AppStore,
        connector: Connector? = nil,
        relayPairing: (any RelayAutoPairing)? = nil,
        defaults: UserDefaults = .standard,
        clock: @escaping () -> Date = Date.init,
        snapshotHeartbeatInterval: TimeInterval = 300
    ) {
        self.store = store
        self.relayPairing = relayPairing ?? PushRelayClient.shared
        self.defaults = defaults
        self.clock = clock
        self.snapshotHeartbeatInterval = snapshotHeartbeatInterval
        self.connector =
            connector ?? { [store] host in
                guard let key = try? store.key(for: host), let hops = try? store.hops(for: host) else { return nil }
                let connection = SSHConnection(
                    host: host, key: key, knownHosts: store.knownHosts, hops: hops)
                do {
                    try await connection.connect()
                } catch {
                    return nil
                }
                return connection
            }
        snapshot = SnapshotStore.shared.load()
    }

    var enabled: Bool {
        defaults.bool(forKey: AppSettings.agentNotifyKey)
    }

    static func windowKey(hostID: UUID, session: String, windowIndex: Int) -> String {
        "\(hostID):\(session):\(windowIndex)"
    }

    static func herdrAgentKey(hostID: UUID, session: String, paneID: String) -> String {
        "\(hostID):herdr:\(session):\(paneID)"
    }

    static func herdrWorkspaceKey(hostID: UUID, session: String, workspaceID: String) -> String {
        "\(hostID):herdr:\(session):\(workspaceID)"
    }

    func markFinished(hostID: UUID, session: String, windowIndex: Int) {
        unseenFinished.insert(Self.windowKey(hostID: hostID, session: session, windowIndex: windowIndex))
    }

    func markSeen(hostID: UUID, session: String, windowIndex: Int) {
        unseenFinished.remove(Self.windowKey(hostID: hostID, session: session, windowIndex: windowIndex))
    }

    func markHerdrSeen(hostID: UUID, session: String, paneIDs: [String]) {
        for paneID in paneIDs {
            unseenFinished.remove(Self.herdrAgentKey(hostID: hostID, session: session, paneID: paneID))
        }
    }

    func shouldNotify(key: String) -> Bool {
        let now = Date()
        notifiedAt = notifiedAt.filter { now.timeIntervalSince($0.value) < 60 }
        if let last = notifiedAt[key], now.timeIntervalSince(last) < 60 { return false }
        notifiedAt[key] = now
        return true
    }

    func startPolling() {
        guard enabled, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        for connection in connections.values {
            Task { await connection.disconnect() }
        }
        connections = [:]
    }

    func pollOnce() async {
        let hosts = store.hosts
        let activeHostIDs = Set(hosts.map(\.id))
        for staleID in connections.keys where !activeHostIDs.contains(staleID) {
            if let stale = connections.removeValue(forKey: staleID) {
                Task { await stale.disconnect() }
            }
            workspaceCache.removeValue(forKey: staleID)
        }
        let tasks = hosts.map { host in Task { await self.pollHost(host) } }
        let results = await withTaskCancellationHandler {
            var polls: [HostPoll?] = []
            for task in tasks { polls.append(await task.value) }
            return polls
        } onCancel: {
            for task in tasks { task.cancel() }
        }
        guard !Task.isCancelled else { return }
        var samples: [AgentActivityTracker.Sample] = []
        var snapshots: [SessionSnapshot.Window] = []
        var targets: [String: WindowTarget] = [:]
        var herdrKeys: Set<String> = []
        var unobservedPrefixes: [String] = []
        var complete = true
        for poll in results.compactMap({ $0 }) {
            samples += poll.samples
            snapshots += poll.snapshots
            targets.merge(poll.targets) { $1 }
            herdrKeys.formUnion(poll.herdrKeys)
            unobservedPrefixes += poll.unobservedPrefixes
            complete = complete && poll.complete
        }
        lastHerdrStatus = StatusCarryOver.pruned(
            lastHerdrStatus, observed: herdrKeys, unobservedPrefixes: unobservedPrefixes)
        let transitions = complete ? tracker.update(samples) : []
        for transition in transitions where transition.status == .idle {
            unseenFinished.insert(transition.key)
        }
        let now = clock()
        let changed = self.snapshot?.windows != snapshots
        let heartbeatDue =
            lastSnapshotSavedAt.map { now.timeIntervalSince($0) >= snapshotHeartbeatInterval } ?? true
        if changed || heartbeatDue {
            let snapshot = SessionSnapshot(windows: snapshots, updatedAt: now)
            if changed {
                self.snapshot = snapshot
            }
            lastSnapshotSavedAt = now
            SnapshotStore.save(snapshot)
            WidgetCenter.shared.reloadTimelines(ofKind: "pocketshell-sessions")
            WatchRelay.shared.push(snapshot)
        }
        for transition in transitions {
            notify(transition, userInfo: targets[transition.key]?.userInfo)
        }
    }

    private struct WindowTarget: Sendable {
        let hostID: String
        let session: String
        let windowIndex: Int

        var userInfo: [String: Any] { ["hostID": hostID, "session": session, "windowIndex": windowIndex] }
    }

    private struct HostPoll: Sendable {
        var samples: [AgentActivityTracker.Sample] = []
        var snapshots: [SessionSnapshot.Window] = []
        var targets: [String: WindowTarget] = [:]
        var herdrKeys: Set<String> = []
        var unobservedPrefixes: [String]
        var complete = true
    }

    private func pollHost(_ host: HostConfig) async -> HostPoll? {
        let herdrPrefix = "\(host.id):herdr:"
        var result = HostPoll(unobservedPrefixes: [herdrPrefix])
        let requestedSessions = store.tmuxSessions(for: host)
        guard backoff.shouldAttempt(host.id) else { return result }
        let connected = await connection(for: host)
        if Task.isCancelled { return nil }
        guard let connection = connected else {
            backoff.recordFailure(host.id)
            return result
        }
        backoff.recordSuccess(host.id)
        result.unobservedPrefixes = []
        await refreshHookPush(host, using: connection)
        await autoPairRelay(host, using: connection)
        if !requestedSessions.isEmpty {
            let sessionsOutput = (try? await connection.exec(Tmux.listSessionsCommand())) ?? ""
            canonicalizeSavedTabs(
                for: host,
                using: Tmux.canonicalSessionMap(sessionsOutput, requested: requestedSessions)
            )
            let sessions = Tmux.canonicalSessionNames(sessionsOutput, requested: requestedSessions)
            let records = store.savedTabs[host.id.uuidString] ?? []
            for session in sessions {
                if Task.isCancelled { return nil }
                let cacheKey = "\(host.id):\(session)"
                let cached = tmuxCaptureCache[cacheKey]
                let captureCmd = Tmux.capturePanesDeltaCommand(
                    session: session, knownHashes: cached?.hashes ?? [:])
                guard let windowsOutput = try? await execBounded(connection, Tmux.listWindowsCommand(session: session)),
                    let capturesOutput = try? await execBounded(connection, captureCmd)
                else {
                    result.complete = false
                    continue
                }
                let delta = Tmux.parseDeltaPaneCaptures(
                    capturesOutput, previous: cached?.captures ?? [:], previousHashes: cached?.hashes ?? [:])
                tmuxCaptureCache[cacheKey] = (delta.captures, delta.hashes)
                let captures = delta.captures
                for window in Tmux.parseWindows(windowsOutput) {
                    let text = captures[window.index] ?? ""
                    let status = AgentStatus.classify(text)
                    let key = "\(host.id):\(session):\(window.index)"
                    let displayName = Tmux.windowDisplayName(window: window, session: session, records: records)
                    if status == .busy { unseenFinished.remove(key) }
                    result.targets[key] = WindowTarget(
                        hostID: host.id.uuidString, session: session, windowIndex: window.index)
                    result.samples.append(
                        .init(
                            key: key,
                            title: "\(host.name) \(session):\(window.index) \(displayName)",
                            status: status
                        ))
                    result.snapshots.append(
                        .init(
                            host: host.name,
                            session: session,
                            index: window.index,
                            name: "\(window.index): \(displayName)",
                            status: status.label,
                            lastLine: Tmux.previewLines(text, count: 12)
                        ))
                }
            }
        }
        let shouldQueryHerdr = herdrProbe.isInstalled(host.id) || herdrProbe.needsRefresh(host.id)
        let herdrOutput: String?
        if shouldQueryHerdr {
            do {
                let output = try await execBounded(connection, Herdr.listSessionsCommand())
                herdrOutput = output
                herdrProbe.record(!Herdr.parseSessions(output).isEmpty, for: host.id)
            } catch let error as SSHError {
                if case .commandFailed = error {
                    herdrProbe.record(false, for: host.id)
                    herdrOutput = ""
                } else {
                    herdrOutput = nil
                }
            } catch {
                herdrOutput = nil
            }
        } else {
            herdrOutput = ""
        }
        if Task.isCancelled { return nil }
        let herdrSessions = herdrOutput.map { Herdr.parseSessions($0).filter(\.running) } ?? []
        if herdrOutput == nil { result.unobservedPrefixes = [herdrPrefix] }
        if !requestedSessions.isEmpty || !herdrSessions.isEmpty {
            await syncWorkspace(for: host, using: connection)
        }
        for session in herdrSessions {
            let snapKey = "\(host.id):\(session.name)"
            let cached = herdrSnapshotCache[snapKey]
            let command = Herdr.deltaSnapshotCommand(session: .local(session.name), lastHash: cached?.hash)
            guard let output = try? await execBounded(connection, command),
                let delta = Herdr.parseDeltaSnapshot(output)
            else {
                result.unobservedPrefixes.append("\(herdrPrefix)\(session.name):")
                continue
            }
            let snapshot: HerdrSnapshot
            switch delta {
            case .unchanged:
                guard let previous = cached?.snapshot else {
                    result.unobservedPrefixes.append("\(herdrPrefix)\(session.name):")
                    continue
                }
                snapshot = previous
            case .updated(let fresh, let hash):
                snapshot = fresh
                herdrSnapshotCache[snapKey] = (fresh, hash)
            }
            if Task.isCancelled { return nil }
            let workspaces = Dictionary(uniqueKeysWithValues: snapshot.workspaces.map { ($0.id, $0) })
            for agent in snapshot.agents {
                let key = Self.herdrAgentKey(hostID: host.id, session: session.name, paneID: agent.paneID)
                result.herdrKeys.insert(key)
                let workspace = workspaces[agent.workspaceID]
                let title = agent.sessionTitle ?? agent.displayAgent ?? agent.agent ?? "agent"
                let workspaceLabel = workspace?.label ?? agent.workspaceID
                let previous = lastHerdrStatus[key]
                if agent.status == .working || agent.status == .idle { unseenFinished.remove(key) }
                if previous != nil, previous != .done, agent.status == .done { unseenFinished.insert(key) }
                if let previous, previous != agent.status, agent.status == .blocked || agent.status == .done {
                    notifyHerdr(
                        host: host,
                        session: session.name,
                        workspaceID: agent.workspaceID,
                        paneID: agent.paneID,
                        title: "\(host.name) · \(workspaceLabel) · \(title)",
                        status: agent.status
                    )
                }
                lastHerdrStatus[key] = agent.status
                result.snapshots.append(
                    .init(
                        host: host.name,
                        session: session.name,
                        index: workspace?.number ?? 0,
                        name: "\(workspaceLabel) · \(title)",
                        status: agent.status.pocketShellLabel,
                        lastLine: agent.title ?? agent.status.pocketShellLabel,
                        backend: "herdr",
                        workspaceID: agent.workspaceID,
                        paneID: agent.paneID
                    ))
            }
        }
        return result
    }

    func syncWorkspaceNow(for host: HostConfig) async {
        guard let connection = await connection(for: host) else { return }
        await syncWorkspace(for: host, using: connection)
    }

    func herdrSessions(for host: HostConfig) async -> [HerdrSession] {
        if let fixture = ProcessInfo.processInfo.environment["PS_UI_TEST_HERDR_SESSIONS"] {
            return Herdr.parseSessions(fixture)
        }
        guard let connection = await connection(for: host),
            let output = try? await execBounded(connection, Herdr.listSessionsCommand())
        else { return [] }
        let sessions = Herdr.parseSessions(output)
        herdrProbe.record(!sessions.isEmpty, for: host.id)
        return sessions
    }

    func existingConnection(for hostID: UUID) async -> (any MonitorConnection)? {
        guard let existing = connections[hostID], await existing.isConnected else { return nil }
        return existing
    }

    private func execBounded(_ connection: any MonitorConnection, _ command: String, timeout: Double = 12) async throws
        -> String
    {
        try await withDeadline(seconds: timeout) {
            try await connection.exec(command)
        }
    }

    private func syncWorkspace(for host: HostConfig, using connection: any MonitorConnection) async {
        guard ProcessInfo.processInfo.environment["PS_UI_TEST"] != "1" else { return }
        let hostID = host.id.uuidString
        let cached = workspaceCache[host.id]
        guard let output = try? await execBounded(connection, WorkspaceSync.deltaReadCommand(lastHash: cached?.hash))
        else { return }
        let remote: HostWorkspace?
        switch WorkspaceSync.parseDeltaRead(output) {
        case .unchanged:
            remote = cached?.workspace
        case .missing:
            workspaceCache.removeValue(forKey: host.id)
            remote = nil
        case .updated(let workspace, let hash):
            if let hash { workspaceCache[host.id] = (workspace, hash) }
            remote = workspace
        }
        switch WorkspaceSync.action(
            localUpdatedAt: store.workspaceUpdatedAt(hostID: hostID),
            remote: remote
        ) {
        case .push:
            if let command = WorkspaceSync.writeCommand(store.localWorkspace(hostID: hostID), replacing: remote) {
                if (try? await execBounded(connection, command)) != nil {
                    workspaceCache.removeValue(forKey: host.id)
                }
            }
        case .apply(let remote):
            store.applyRemoteWorkspace(hostID: hostID, remote)
        case .none:
            break
        }
    }

    private func canonicalizeSavedTabs(for host: HostConfig, using sessions: [String: String]) {
        let key = host.id.uuidString
        guard var tabs = store.savedTabs[key] else { return }
        for index in tabs.indices {
            if let session = tabs[index].tmuxSession, let canonical = sessions[session] {
                tabs[index].tmuxSession = canonical
                if tabs[index].tabGroup.map(Tmux.baseSessionName) == canonical {
                    tabs[index].tabGroup = canonical
                }
            }
        }
        if tabs != store.savedTabs[key] {
            store.savedTabs[key] = tabs
        }
        if let session = host.tmuxSession, let canonical = sessions[session], canonical != session,
            let index = store.hosts.firstIndex(where: { $0.id == host.id })
        {
            store.hosts[index].tmuxSession = canonical
        }
    }

    func shouldPostLocal(userInfo: [String: Any]?) -> Bool {
        guard let id = userInfo?["hostID"] as? String, let hostID = UUID(uuidString: id) else { return true }
        return !hasHookPush(hostID: hostID)
    }

    func hasHookPush(hostID: UUID) -> Bool {
        hookPush.isInstalled(hostID)
    }

    private func refreshHookPush(_ host: HostConfig, using connection: any MonitorConnection) async {
        guard hookPush.needsRefresh(host.id) else { return }
        guard let output = try? await connection.exec(HookPushCache.detectCommand),
            let installed = HookPushCache.parse(output)
        else { return }
        hookPush.record(installed, for: host.id)
    }

    private func autoPairRelay(_ host: HostConfig, using connection: any MonitorConnection) async {
        guard relayProbe.needsRefresh(host.id) else { return }
        let output: String
        do {
            output = try await execBounded(connection, PushRelayProvision.readCommand)
        } catch let error as SSHError {
            if case .commandFailed = error {
                relayProbe.record(true, for: host.id)
            }
            return
        } catch {
            return
        }
        relayProbe.record(true, for: host.id)
        guard let provision = PushRelayProvision.parse(output),
            provision.shouldConfigure(
                currentURL: relayPairing.configuredURL, isConfigured: relayPairing.isConfigured,
                attempted: relayAttempted)
        else { return }

        relayAttempted.insert(provision.url)
        relayPairing.proposePairing(provision, hostName: host.name)
    }

    func connection(for host: HostConfig) async -> (any MonitorConnection)? {
        if let existing = connections[host.id], await existing.isConnected {
            return existing
        }
        guard let connection = await connector(host) else { return nil }
        if Task.isCancelled {
            await connection.disconnect()
            return nil
        }
        connections[host.id] = connection
        return connection
    }

    private func notify(_ transition: AgentActivityTracker.Transition, userInfo: [String: Any]?) {
        if transition.key == visibleWindowKey { return }
        if !shouldPostLocal(userInfo: userInfo) { return }
        if transition.status == .waiting, !shouldNotify(key: transition.key) { return }
        let content = UNMutableNotificationContent()
        content.title = transition.status == .waiting ? "Agent needs input" : "Agent finished"
        content.body = transition.title
        content.sound = .default
        if transition.status == .waiting {
            content.categoryIdentifier = ApprovalService.category
        }
        if let userInfo {
            content.userInfo = userInfo
        }
        let request = UNNotificationRequest(
            identifier: "agent-\(transition.key)-\(Date().timeIntervalSince1970)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    private func notifyHerdr(
        host: HostConfig,
        session: String,
        workspaceID: String,
        paneID: String,
        title: String,
        status: HerdrAgentStatus
    ) {
        guard !PushRelayClient.shared.hasInstalledPlugin(hostID: host.id) else { return }
        let workspaceKey = Self.herdrWorkspaceKey(hostID: host.id, session: session, workspaceID: workspaceID)
        let agentKey = Self.herdrAgentKey(hostID: host.id, session: session, paneID: paneID)
        guard visibleWindowKey != workspaceKey, shouldNotify(key: agentKey) else { return }
        let content = UNMutableNotificationContent()
        content.title = status == .blocked ? "Agent needs input" : "Agent finished"
        content.body = title
        content.sound = .default
        if status == .blocked {
            content.categoryIdentifier = ApprovalService.category
        }
        content.userInfo = [
            "hostID": host.id.uuidString,
            "backend": "herdr",
            "session": session,
            "workspaceID": workspaceID,
            "paneID": paneID,
        ]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: "herdr-\(agentKey)-\(Date().timeIntervalSince1970)",
                content: content,
                trigger: nil
            ))
    }

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        Self.scheduleBackgroundRefresh()
        finishBackgroundRefresh(backgroundRefreshTask, success: false)
        backgroundRefreshTask = task
        let work = Task { [weak self, weak task] in
            guard let self, let task else { return }
            await self.pollOnce()
            self.stopPolling()
            self.finishBackgroundRefresh(task, success: !Task.isCancelled)
        }
        backgroundRefreshWork = work
        task.expirationHandler = { [weak self, weak task] in
            Task { @MainActor [weak self, weak task] in
                guard let self, let task else { return }
                self.backgroundRefreshWork?.cancel()
                self.finishBackgroundRefresh(task, success: false)
            }
        }
    }

    private func finishBackgroundRefresh(_ task: BGAppRefreshTask?, success: Bool) {
        guard let task, backgroundRefreshTask === task else { return }
        backgroundRefreshTask = nil
        backgroundRefreshWork = nil
        task.setTaskCompleted(success: success)
    }
}

extension AgentStatus {
    var label: String {
        switch self {
        case .busy: "busy"
        case .waiting: "needs input"
        case .idle: "idle"
        }
    }
}

extension HerdrAgentStatus {
    var pocketShellLabel: String {
        switch self {
        case .working: "busy"
        case .blocked: "needs input"
        case .done: "done"
        case .idle: "idle"
        case .unknown: "unknown"
        }
    }

    var tabStatus: AgentStatus? {
        switch self {
        case .working: .busy
        case .blocked: .waiting
        case .done, .idle: .idle
        case .unknown: nil
        }
    }
}
