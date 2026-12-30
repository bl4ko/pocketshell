import BrainKit
import HerdrKit
import KeyKit
import Models
import MonitorKit
import SSHKit
import SwiftUI
import TerminalUI
import TmuxKit
import UIKit
import UserNotifications
import VoiceKit

struct TerminalTab: Identifiable {
    let id = UUID()
    let controller: ConnectionController
    var name: String?
    var tmuxWindowName: String?
    var group: String
    let number: Int
}

struct TabJumpItem: Identifiable {
    let id: UUID
    let label: String
    let status: AgentStatus?
    let preview: @MainActor () -> String
    let selected: Bool
    let record: TabRecord
    let group: String
}

struct TabJumpGroup: Identifiable {
    var id: String { name }
    let name: String
    let items: [TabJumpItem]
}

struct HostTabsScreen: View {
    private enum TabSheet: String, Identifiable {
        case switcher, newTab
        var id: String { rawValue }
    }

    @EnvironmentObject var store: AppStore
    @EnvironmentObject var monitor: SessionMonitor
    @ObservedObject private var router = NotificationRouter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var tabs: [TerminalTab] = []
    @State private var selectedTab: UUID?
    @State private var tabStatuses: [UUID: AgentStatus] = [:]
    @State private var unseenFinished: Set<UUID> = []
    @State private var lastTabStatus: [UUID: AgentStatus] = [:]
    @State private var tabQuickReplies: [UUID: [Int]] = [:]
    @State private var tabAgentRunning: [UUID: Bool] = [:]
    @State private var tabTracker = AgentActivityTracker()
    @State private var tabResolver = TabStatusResolver()
    @StateObject private var connectionPool = HostConnectionPoolHolder()
    @State private var showSnippets = false
    @State private var tabSheet: TabSheet?
    @State private var showHerdrSwitcher = false
    @State private var herdrFocus = false
    @State private var showFiles = false
    @State private var showDiff = false
    @State private var showForward = false
    @State private var addingSnippet = false
    @State private var editingSnippet: Snippet?
    @State private var renamingTab: UUID?
    @State private var renameText = ""
    @AppStorage(AppSettings.developerModeKey) private var developerMode = false
    @AppStorage(AppSettings.uiScaleKey) private var uiScale = 1.0
    @State private var menuTab: UUID?
    @State private var collapsedTabGroups: Set<String> = []
    @State private var loadedCollapsedTabGroups = false
    @StateObject private var skipPermissions = SkipPermissionsFlow()
    @StateObject private var voiceBrain = VoiceBrainSession()

    let host: HostConfig
    var herdrDestination: HerdrHostDestination?
    var onSwitchHost: ((HostConfig) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            if !herdrOnly, !herdrFocus, tabs.count > 1 {
                TabStripView(
                    tabs: $tabs,
                    selectedTab: $selectedTab,
                    collapsedTabGroups: $collapsedTabGroups,
                    menuTab: $menuTab,
                    renamingTab: $renamingTab,
                    renameText: $renameText,
                    tabStatuses: tabStatuses,
                    tabLabel: tabLabel,
                    isUnseen: isUnseen,
                    onClose: { closeTab(id: $0) },
                    onPersist: persistTabs,
                    onSaveCollapsed: saveCollapsedTabGroups,
                    onApplyRename: applyRename,
                    onSkipPermissions: requestSkipPermissions
                )
            }
            ZStack {
                if tabs.isEmpty, !herdrOnly {
                    ProgressView("Checking saved tabs…")
                        .font(PocketshellTheme.mono(13))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(tabs) { tab in
                    TerminalScreen(
                        connection: tab.controller,
                        host: host,
                        isActive: tab.id == selectedTab,
                        quickReplyOptions: tabQuickReplies[tab.id] ?? [],
                        onQuickReply: { tabQuickReplies[tab.id] = [] },
                        voiceBrain: voiceBrain,
                        onVoiceBrain: toggleVoiceBrain,
                        onSendUnsent: { await VoiceBrainSession.send($0, io: brainIO) }
                    )
                    .opacity(tab.id == selectedTab ? 1 : 0)
                    .allowsHitTesting(tab.id == selectedTab)
                    .accessibilityHidden(tab.id != selectedTab)
                }
            }
        }
        .overlay {
            if herdrFocus, let activeController {
                HerdrFocusControls(
                    state: activeController.herdr,
                    onSwitcher: { showHerdrSwitcher = true },
                    onExit: { setHerdrFocus(false) })
            } else if herdrOnly {
                ObservingController(controller: activeController) { controller in
                    if let controller, let message = controller.phase.herdrNotice {
                        ContentUnavailableView {
                            Label("Herdr unavailable", systemImage: "square.stack.3d.up")
                        } description: {
                            Text(message)
                        } actions: {
                            Button {
                                Task { await controller.retryHerdrDiscovery() }
                            } label: {
                                Text("Retry")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("herdr-retry")
                            Button("Open Shells & tmux") { onSwitchHost?(host) }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                                .accessibilityIdentifier("herdr-open-shells")
                        }
                        .background(PocketshellTheme.paper)
                    }
                }
            }
        }
        .background(tabShortcuts)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hidesSystemBackButton)
        .toolbar(herdrFocus ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(herdrFocus)
        .toolbarBackground(PocketshellTheme.paper, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            #if targetEnvironment(macCatalyst)
                ToolbarItem(placement: .principal) {
                    ObservingController(controller: activeController) { _ in hostSwitcher }
                }.withoutGlass()
            #else
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .accessibilityLabel("Back")
                }.withoutGlass()
                ToolbarItem(placement: .principal) {
                    ObservingController(controller: activeController) { _ in hostSwitcher }
                        .frame(width: 150)
                }.withoutGlass()
            #endif
            if herdrOnly {
                ToolbarItem(placement: .topBarTrailing) {
                    herdrSwitcherButton
                }.withoutGlass()
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        setHerdrFocus(true)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityLabel("Focus mode")
                    .accessibilityIdentifier("herdr-focus")
                }.withoutGlass()
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    ObservingController(controller: activeController) { controller in
                        if controller?.isHerdrAttached == true {
                            herdrSwitcherButton
                        } else {
                            Button {
                                tabSheet = .switcher
                            } label: {
                                Image(systemName: "rectangle.split.3x1")
                            }
                            #if targetEnvironment(macCatalyst)
                                .keyboardShortcut("k", modifiers: .command)
                            #endif
                            .accessibilityIdentifier("tmux-sessions")
                        }
                    }
                }.withoutGlass()
            }
            ToolbarItem(placement: .topBarTrailing) {
                ObservingController(controller: activeController) { controller in
                    moreMenu(herdr: controller?.isHerdrAttached == true)
                }
            }.withoutGlass()
            if !herdrOnly {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        tabSheet = .newTab
                    } label: {
                        Image(systemName: "plus.square.on.square")
                            .foregroundStyle(PocketshellTheme.accent)
                    }
                    .keyboardShortcut("t", modifiers: .command)
                    .disabled(activeController == nil)
                    .accessibilityIdentifier("new-tab")
                }.withoutGlass()
            }
        }
        .sheet(isPresented: $showHerdrSwitcher) {
            if let activeController {
                HerdrSwitcherSheet(
                    controller: activeController, hostName: host.name, localServer: localHerdrServer,
                    onOpen: { openHerdrSessionInNewTab(session: $0, workspaceID: nil) })
            }
        }
        .sheet(isPresented: $showDiff) {
            if let activeController {
                DiffView(controller: activeController)
            }
        }
        .sheet(isPresented: $showSnippets) {
            snippetPicker
        }
        .sheet(item: $tabSheet) { sheet in
            switch sheet {
            case .switcher:
                TmuxJumpSheet(
                    controller: activeController,
                    tabItems: tabJumpItems,
                    hostName: host.name,
                    orderKey: host.id.uuidString,
                    onSelectTab: selectTab,
                    onAddTab: { tabSheet = .newTab },
                    onOpenWindowInNewTab: openWindowInNewTab,
                    onRenameSession: renameSessionReferences,
                    onRenameTab: { id, name in renameTab(id: id, name: name) },
                    onCloseTab: { id in closeTab(id: id) },
                    onMoveTab: moveTab
                )
            case .newTab:
                if let activeController {
                    WindowDashboardSheet(connection: activeController, host: host, onSelect: openNewTab)
                }
            }
        }
        .sheet(isPresented: $showFiles) {
            FileBrowserView(controller: activeController)
        }
        .sheet(isPresented: $showForward) {
            PortForwardSheet(controller: activeController)
        }
        .skipPermissionsAlerts(skipPermissions)
        .onAppear {
            loadCollapsedTabGroups()
            if tabs.isEmpty {
                if let herdrDestination {
                    consumePendingTarget()
                    if tabs.isEmpty {
                        if let session = herdrDestination.session {
                            openHerdrSessionInNewTab(
                                session: .local(session), workspaceID: herdrDestination.workspaceID)
                        } else {
                            addTab()
                        }
                    }
                } else if !(store.savedTabs[host.id.uuidString] ?? []).isEmpty {
                    restoreTabs()
                    consumePendingTarget()
                }
            } else {
                consumePendingTarget()
            }
        }
        .onChange(of: router.pending) { _, _ in
            consumePendingTarget()
        }
        .onChange(of: store.savedTabs[host.id.uuidString]) { _, _ in
            reconcileTabs()
        }
        .onChange(of: monitor.unseenFinished) { old, new in
            for tab in tabs where tab.id != selectedTab {
                if let key = tmuxKey(tab), new.contains(key), !old.contains(key) {
                    promoteTab(id: tab.id)
                }
            }
        }
        .onChange(of: selectedTab, initial: true) { old, _ in
            if herdrFocus, old != selectedTab {
                herdrFocus = false
                if let previous = tabs.first(where: { $0.id == old }) {
                    Task { await previous.controller.setHerdrFocusMode(false) }
                }
            }
            if let tab = tabs.first(where: { $0.id == selectedTab }) {
                clearUnseen(tab)
            }
            monitor.visibleWindowKey = tabs.first { $0.id == selectedTab }.flatMap(tmuxKey)
            for tab in tabs {
                tab.controller.bridge.setLive(tab.id == selectedTab)
            }
            let focusedElsewhere = tabs.contains { $0.id != selectedTab && $0.controller.bridge.isTerminalFocused }
            if focusedElsewhere {
                tabs.first { $0.id == selectedTab }?.controller.bridge.setTerminalFocused(true)
            }
            activeController?.nudgeTmuxSizing()
        }
        .onDisappear {
            voiceBrain.end(reason: "left host screen")
            monitor.visibleWindowKey = nil
            let pool = connectionPool
            let closingTabs = tabs
            Task {
                for tab in closingTabs {
                    if tab.controller.herdr.focusMode {
                        await tab.controller.setHerdrFocusMode(false)
                    }
                    await tab.controller.stop()
                }
                await pool.disconnectAll()
            }
            let savedTabs = store.savedTabs[host.id.uuidString]
            if WorkspacePoll.shouldSyncOnExit(herdrOnly: herdrOnly, savedTabCount: savedTabs?.count) {
                Task { await monitor.syncWorkspaceNow(for: host) }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else {
                monitor.visibleWindowKey = nil
                return
            }
            monitor.visibleWindowKey = tabs.first { $0.id == selectedTab }.flatMap(tmuxKey)
            activeController?.nudgeTmuxSizing()
            var tick = 0
            while !Task.isCancelled {
                if WorkspacePoll.isDue(tick: tick, herdrOnly: herdrOnly, monitorEnabled: monitor.enabled) {
                    // A tab poll can persist names and advance the local workspace timestamp.
                    await monitor.syncWorkspaceNow(for: host)
                    guard !Task.isCancelled else { return }
                    if tick == 0 {
                        if tabs.isEmpty { restoreTabs() }
                        consumePendingTarget()
                    }
                }
                if tick == 0 {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                }
                if tick % 3 == 0 {
                    await pollTabs(refreshMetadata: tick % 6 == 0)
                } else {
                    await pollSelectedTab()
                }
                tick += 1
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .paperScreen()
    }

    private func moreMenu(herdr: Bool) -> some View {
        Menu {
            if herdr, !herdrOnly {
                Button {
                    setHerdrFocus(true)
                } label: {
                    Label("Focus Mode", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityIdentifier("menu-herdr-focus")
                Button {
                    tabSheet = .switcher
                } label: {
                    Label("Tabs & tmux", systemImage: "rectangle.split.3x1")
                }
                .accessibilityIdentifier("menu-tmux-sessions")
            }
            Button {
                activeController?.composerVisible = true
            } label: {
                Label("Compose", systemImage: "text.bubble")
            }
            .accessibilityIdentifier("menu-compose")
            Button {
                activeController?.findVisible = true
            } label: {
                Label("Find", systemImage: "magnifyingglass")
            }
            Button {
                showSnippets = true
            } label: {
                Label("Snippets", systemImage: "text.badge.plus")
            }
            if let selectedTab, tabStatuses[selectedTab] != nil, activeController?.herdrMachine == nil {
                Button {
                    requestSkipPermissions(selectedTab)
                } label: {
                    Label("Skip Permissions", systemImage: "exclamationmark.shield")
                }
                .accessibilityIdentifier("menu-skip-permissions")
            }
            Button {
                showDiff = true
            } label: {
                Label("Diff", systemImage: "arrow.triangle.branch")
            }
            .accessibilityIdentifier("menu-diff")
            Button {
                showFiles = true
            } label: {
                Label("Files", systemImage: "folder")
            }
            Button {
                showForward = true
            } label: {
                Label("Port forward", systemImage: "network")
            }
            if developerMode {
                Button {
                    Task { UIPasteboard.general.string = await debugReport() }
                } label: {
                    Label("Copy Debug Report", systemImage: "doc.on.doc")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityIdentifier("terminal.more")
    }

    private var herdrSwitcherButton: some View {
        Button {
            showHerdrSwitcher = true
        } label: {
            Image(systemName: "square.stack.3d.up")
        }
        #if targetEnvironment(macCatalyst)
            .keyboardShortcut("k", modifiers: .command)
        #endif
        .accessibilityLabel("Herdr switcher")
        .accessibilityIdentifier("herdr-switcher")
    }

    private func setHerdrFocus(_ on: Bool) {
        guard let controller = activeController, !on || controller.isHerdrAttached else { return }
        herdrFocus = on
        Task { await controller.setHerdrFocusMode(on) }
    }

    private var activeController: ConnectionController? {
        tabs.first { $0.id == selectedTab }?.controller
    }

    private var herdrOnly: Bool { herdrDestination != nil }

    private var localHerdrServer: HerdrServer {
        if let session = activeController?.herdrTarget?.session.localSession { return .local(session) }
        let open = tabs.lazy.compactMap { $0.controller.herdrTarget?.session.localSession }.first
        return .local(open ?? herdrDestination?.session ?? "default")
    }

    private func debugReport() async -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        #if targetEnvironment(macCatalyst)
            let platform = "Mac Catalyst"
        #else
            let platform = UIDevice.current.systemName
        #endif
        let localTabs = tabs.map { tab in
            let tmux = tab.controller.tmuxTarget
            let herdr = tab.controller.herdrTarget
            return [
                tab.id == selectedTab ? "selected" : "hidden",
                "label=\(tabLabel(tab))",
                "group=\(tab.group)",
                "target=\(herdr.map { "herdr:\($0.session.key):\($0.workspaceID ?? "-")" } ?? tmux.map { "tmux:\($0.session):\($0.windowIndex.map(String.init) ?? "-"):\($0.windowID ?? "-")" } ?? "plain")",
                tab.controller.diagnosticSummary,
            ].joined(separator: " | ")
        }.joined(separator: "\n")
        let remote = await activeController?.tmuxDiagnostics() ?? "unavailable: no active tab"
        return """
            PocketShell debug report
            app=\(version) build=\(build)
            platform=\(platform) os=\(ProcessInfo.processInfo.operatingSystemVersionString) model=\(UIDevice.current.model)
            scene=\(String(describing: scenePhase)) tabs=\(tabs.count)

            [local tabs]
            \(localTabs)

            [voice]
            \(VoiceListener.report)
            brain: \(voiceBrain.report)

            [remote tmux]
            \(remote)
            """
    }

    private var hidesSystemBackButton: Bool {
        #if targetEnvironment(macCatalyst)
            false
        #else
            true
        #endif
    }

    private var connectionPhase: ConnectionController.Phase { activeController?.phase ?? .idle }

    private var hostSwitcher: some View {
        Menu {
            ForEach(store.hosts.filter { $0.id != host.id }) { candidate in
                Button(candidate.name) {
                    onSwitchHost?(candidate)
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(host.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(PocketshellTheme.mono(14, weight: .bold))
                    .minimumScaleFactor(1 / max(1, uiScale))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(PocketshellTheme.ink)
                    .layoutPriority(1)
                Circle()
                    .fill(connectionPhase.indicatorColor)
                    .frame(width: 7, height: 7)
                    .fixedSize()
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .foregroundStyle(PocketshellTheme.muted)
                    .fixedSize()
            }
            .frame(width: 144)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(host.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("host-switcher")
        .accessibilityValue(notificationTestTarget ?? connectionPhase.connectionLabel)
    }

    private var notificationTestTarget: String? {
        guard ProcessInfo.processInfo.environment["PS_UI_TEST"] == "1",
            ProcessInfo.processInfo.environment["PS_UI_TEST_NOTIFICATION_TARGET"] != nil
        else { return nil }
        let pending = router.pending == nil ? "consumed" : "pending"
        if let target = activeController?.herdrTarget {
            return "herdr:\(target.session.key):\(target.workspaceID ?? "-"):\(pending):\(tabs.count)"
        }
        if let target = activeController?.tmuxTarget {
            return "tmux:\(target.session):\(target.windowIndex.map(String.init) ?? "-"):\(pending)"
        }
        return pending
    }

    private var tabJumpItems: [TabJumpItem] {
        tabs.map { tab in
            TabJumpItem(
                id: tab.id,
                label: tabLabel(tab),
                status: tabStatuses[tab.id],
                preview: { Tmux.previewLines(tab.controller.bridge.visibleText(), count: 3) },
                selected: tab.id == selectedTab,
                record: record(for: tab),
                group: tab.group
            )
        }
    }

    private func toggleVoiceBrain() {
        guard !voiceBrain.isOn else {
            voiceBrain.end(reason: "voice toggle")
            return
        }
        voiceBrain.start(
            host: host,
            io: brainIO,
            sessions: brainSessions,
            onDictation: dictate)
    }

    private var brainIO: AgentToolbox.IO {
        AgentToolbox.IO(
            exec: { await brainExec($0) },
            focus: { await focusAgent($0) },
            current: { brainTarget },
            tmuxSession: { host.tmuxSession ?? activeController?.tmuxTarget?.session })
    }

    private var brainSessions: SessionToolbox.IO {
        SessionToolbox.IO(
            exec: { await brainExec($0) },
            tabs: { brainTabs },
            screen: { id in
                guard let tab = brainTab(id) else { return nil }
                if tab.id == selectedTab, voiceBrain.expanded || !tab.controller.bridge.isOnScreen { return nil }
                return tab.controller.bridge.visibleText()
            },
            type: { id, text in
                guard let tab = brainTab(id), tab.controller.phase == .attached else { return false }
                tab.controller.sendText(text)
                return true
            },
            focus: { await focusSession($0) },
            newTab: { directory, name in openShellTab(directory: directory, name: name) },
            renameTab: { id, name in
                guard let tab = brainTab(id) else { return false }
                renameTab(id: tab.id, name: name)
                return true
            },
            closeTab: { id in
                guard let tab = brainTab(id) else { return false }
                closeTab(id: tab.id)
                return true
            },
            tmuxSessionRenamed: { renameSessionReferences(from: $0, to: $1) },
            unseen: { session, index in
                monitor.unseenFinished.contains(
                    SessionMonitor.windowKey(hostID: host.id, session: session, windowIndex: index))
            },
            skipPermissions: { await skipPermissionsByVoice(expectedHerdrPaneID: $0) },
            snippets: {
                store.snippets.filter { $0.hostID == nil || $0.hostID == host.id }.sorted {
                    $0.sortOrder < $1.sortOrder
                }
            },
            defaultTmuxSession: { host.tmuxSession ?? activeController?.tmuxTarget?.session },
            view: { await brainView($0, pages: $1) })
    }

    private func brainView(_ action: ViewAction, pages: Int) async -> String? {
        guard let controller = activeController else { return "No tab is open." }
        voiceBrain.expanded = false
        guard await controller.waitForTerminal(), activeController === controller else {
            return "The selected terminal is not on screen."
        }
        let bridge = controller.bridge
        switch action {
        case .bottom, .top, .pageUp, .pageDown:
            guard await controller.scrollForVoice(action, pages: pages), activeController === controller else {
                return "I couldn't verify the scroll position on the phone."
            }
        case .showKeyboard, .hideKeyboard:
            bridge.setTerminalFocused(action == .showKeyboard)
        case .showShortcuts, .hideShortcuts:
            #if targetEnvironment(macCatalyst)
                return "The Mac app has no shortcut panel."
            #else
                bridge.setShortcuts(action == .showShortcuts)
            #endif
        case .focusModeOn, .focusModeOff:
            guard controller.isHerdrAttached else { return "Focus mode works only in a Herdr tab." }
            setHerdrFocus(action == .focusModeOn)
        case .fontBigger, .fontSmaller, .fontReset:
            let step: FontZoom.Step = action == .fontBigger ? .bigger : action == .fontSmaller ? .smaller : .reset
            guard bridge.stepFont(step) else { return "The tab is not on screen yet." }
        }
        return nil
    }

    private var brainTabs: [AppTab] {
        let groups = tabs.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
        return groups.flatMap { group in tabs.filter { $0.group == group } }.map { tab in
            let backend: AppTab.Backend
            if let tmux = tab.controller.tmuxTarget {
                backend = .tmux(session: tmux.session, windowIndex: tmux.windowIndex, windowID: tmux.windowID)
            } else if let herdr = tab.controller.herdrTarget, let session = herdr.session.localSession {
                backend = .herdr(session: session, workspaceID: herdr.workspaceID)
            } else {
                backend = .shell
            }
            return AppTab(
                id: tab.id.uuidString, label: tabLabel(tab), backend: backend, status: tabStatuses[tab.id],
                unseen: isUnseen(tab), isCurrent: tab.id == selectedTab)
        }
    }

    private func brainTab(_ id: String) -> TerminalTab? {
        tabs.first { $0.id.uuidString == id }
    }

    private func focusSession(_ place: BrainSession.Place) async -> Bool {
        voiceBrain.expanded = false
        var expectedWindow: String?
        switch place {
        case .tab(let id, let backend):
            guard let tab = brainTab(id) else { return false }
            selectedTab = tab.id
            if case .tmux(_, _, let windowID) = backend { expectedWindow = windowID }
        case .tmuxSession(let session):
            guard !herdrOnly else { return false }
            openWindowInNewTab(session: session, windowIndex: nil)
        case .tmuxWindow(let session, let windowIndex, let windowID, _):
            guard !herdrOnly else { return false }
            openWindowInNewTab(session: session, windowIndex: windowIndex, windowID: windowID)
            expectedWindow = windowID
        case .herdrWorkspace(let session, let id):
            return await showHerdr(session, target: .workspace(id))
        case .herdrTab(let session, _, let id):
            return await showHerdr(session, target: .tab(id))
        case .herdrPane(let session, _, _, let id):
            return await showHerdr(session, target: .pane(id))
        }
        guard let controller = activeController, await controller.waitForTerminal(tmuxWindowID: expectedWindow) else {
            return false
        }
        return activeController === controller
    }

    private func showHerdr(_ session: String, target: HerdrTarget) async -> Bool {
        if let tab = tabs.first(where: { $0.controller.herdrTarget?.session.localSession == session }) {
            selectedTab = tab.id
        } else {
            guard !herdrOnly else { return false }
            openHerdrSessionInNewTab(session: .local(session), workspaceID: nil)
        }
        guard let controller = activeController, controller.herdrTarget?.session.localSession == session,
            await controller.waitForTerminal(), activeController === controller
        else { return false }
        return await controller.showHerdrForVoice(target) && activeController === controller
    }

    private func openShellTab(directory: String?, name: String?) -> Bool {
        guard !herdrOnly else { return false }
        let controller = makeController()
        if let directory {
            controller.presetPlain(directory: directory)
        } else {
            controller.presetPlain()
        }
        let tab = TerminalTab(controller: controller, name: name, group: "Shells", number: nextTabNumber)
        controller.onExit = { closeTab(id: tab.id) }
        insertTab(tab)
        selectedTab = tab.id
        persistTabs()
        return true
    }

    private func skipPermissionsByVoice(expectedHerdrPaneID: String? = nil) async -> String? {
        guard let id = selectedTab else { return "No tab is open." }
        for _ in 0..<40 where tabs.first(where: { $0.id == id })?.controller.phase != .attached {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard let tab = tabs.first(where: { $0.id == id }), tab.controller.phase == .attached else {
            return "The tab is not connected yet."
        }
        if tab.controller.herdrMachine != nil {
            return Self.skipPermissionsNeedsThisHost
        }
        let process = await tab.controller.agentProbe(expectedHerdrPaneID: expectedHerdrPaneID)
            .flatMap(AgentPermissionSwitch.parseProbe)
        switch AgentPermissionSwitch.plan(for: process, status: tabStatuses[id]) {
        case .failure(let refusal):
            return refusal.message
        case .success(let plan):
            if case .failed(let message) = await tab.controller.skipAgentPermissions(
                plan, expectedHerdrPaneID: expectedHerdrPaneID)
            {
                return message
            }
            return nil
        }
    }

    private func brainExec(_ command: String) async -> String? {
        var controllers = tabs.map(\.controller)
        if let active = activeController {
            controllers.removeAll { $0 === active }
            controllers.insert(active, at: 0)
        }
        for controller in controllers {
            if let output = await controller.run(command) { return output }
        }
        return nil
    }

    private var brainTarget: CurrentTarget? {
        guard let controller = activeController else { return nil }
        if let server = controller.herdrServer {
            return server.localSession.map { CurrentTarget(herdrSession: $0) }
        }
        guard let tmux = controller.tmuxTarget else { return nil }
        return CurrentTarget(tmuxSession: tmux.session, windowIndex: tmux.windowIndex, windowID: tmux.windowID)
    }

    private func focusAgent(_ agent: BrainAgent) async -> Bool {
        switch agent.location {
        case .tmux(let session, let index, let window, let pane):
            return await focusSession(.tmuxWindow(session: session, windowIndex: index, windowID: window, paneID: pane))
        case .herdr(let session, let pane, let tab, let workspace):
            return await focusSession(.herdrPane(session: session, workspaceID: workspace, tabID: tab, paneID: pane))
        }
    }

    private func dictate(_ phrase: String) {
        guard let controller = activeController else { return }
        controller.composerVisible = true
        switch VoiceCommand.apply(phrase, to: &controller.composerDraft) {
        case .submit(let message):
            controller.bridge.sendComposed(message)
        case .keys(let keys):
            controller.bridge.processOutgoing(Data(keys.utf8))
        case .jump(let name):
            Task { _ = await controller.focusHerdrTab(named: name) }
        case .nextAgent:
            Task { _ = await controller.focusHerdrAgentNeedingInput() }
        case .scroll(let up):
            controller.bridge.scrollHalfPage(up: up)
        case .closeKeyboard:
            controller.bridge.closeKeyboard()
        case nil:
            break
        }
    }

    private func makeController() -> ConnectionController {
        let currentHost = store.hosts.first { $0.id == host.id } ?? host
        var resolvedKey: DeviceKeyMaterial = .software(.init())
        var resolvedHops: [SSHHop] = []
        var setupError: String?
        do {
            resolvedKey = try store.key(for: currentHost)
            resolvedHops = try store.hops(for: currentHost)
        } catch {
            setupError = error.localizedDescription
        }
        let controller = ConnectionController(
            host: currentHost,
            key: resolvedKey,
            knownHosts: store.knownHosts,
            hops: resolvedHops,
            pool: connectionPool,
            herdrSessions: monitor.herdrSessions,
            herdrOnly: herdrOnly,
            setupError: setupError
        )
        controller.bridge.skipPermissions = { [weak controller] in
            if let tab = tabs.first(where: { $0.controller === controller }) { requestSkipPermissions(tab.id) }
        }
        return controller
    }

    private static let skipPermissionsNeedsThisHost =
        "Skip Permissions works only for agents on this host, not on a saved Herdr machine."

    private func requestSkipPermissions(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        selectedTab = id
        guard tab.controller.herdrMachine == nil else {
            skipPermissions.notice = Self.skipPermissionsNeedsThisHost
            return
        }
        skipPermissions.request(tab.controller) { tabStatuses[id] }
    }

    private func openNewTab(_ target: WindowDashboardSheet.Target) {
        tabSheet = nil
        switch target {
        case .shell:
            _ = openShellTab(directory: nil, name: nil)
        case .herdr(let session):
            openHerdrSessionInNewTab(session: .local(session.name), workspaceID: nil)
        case .tmux(let session, let window):
            openWindowInNewTab(
                session: session, windowIndex: window?.index, windowID: window?.windowID, name: window?.name)
        }
    }

    private func addTab() {
        let controller = makeController()
        let tab = TerminalTab(controller: controller, group: "Shells", number: nextTabNumber)
        controller.onExit = { closeTab(id: tab.id) }
        insertTab(tab)
        selectedTab = tab.id
        persistTabs()
    }

    private func openWindowInNewTab(session: String, windowIndex: Int?, windowID: String? = nil, name: String? = nil) {
        if let tab = attachedTab(session: session, windowIndex: windowIndex, windowID: windowID) {
            selectTab(tab.id, windowName: name)
            return
        }
        let controller = makeController()
        controller.preset(session: session, windowIndex: windowIndex, windowID: windowID)
        let tab = TerminalTab(controller: controller, tmuxWindowName: name, group: session, number: nextTabNumber)
        controller.onExit = { closeTab(id: tab.id) }
        insertTab(tab)
        selectedTab = tab.id
        persistTabs()
    }

    private func attachedTab(session: String, windowIndex: Int?, windowID: String?) -> TerminalTab? {
        tabs.first { tab in
            guard let target = tab.controller.tmuxTarget, target.session == session else { return false }
            if let windowID, let targetID = target.windowID { return targetID == windowID }
            return windowIndex != nil && target.windowIndex == windowIndex
        }
    }

    private func selectTab(_ id: UUID, windowName: String? = nil) {
        if let windowName, let index = tabs.firstIndex(where: { $0.id == id }) {
            tabs[index].tmuxWindowName = windowName
            persistTabs()
        }
        selectedTab = id
    }

    private func renameSessionReferences(from oldName: String, to newName: String) {
        for tab in tabs {
            tab.controller.sessionRenamed(from: oldName, to: newName)
        }
        for index in tabs.indices where tabs[index].group == oldName {
            tabs[index].group = newName
        }
        if let index = store.hosts.firstIndex(where: { $0.id == host.id }),
            store.hosts[index].tmuxSession == oldName
        {
            store.hosts[index].tmuxSession = newName
        }
        persistTabs()
    }

    private func restoreTabs() {
        if ProcessInfo.processInfo.environment["PS_UI_TEST"] == "1" {
            if let session = ProcessInfo.processInfo.environment["PS_UI_TEST_TMUX_TAB"] {
                openWindowInNewTab(session: session, windowIndex: 0)
                return
            }
            let fixtures = [
                ("stable", ProcessInfo.processInfo.environment["PS_TEST_STATUS_STABLE"]),
                ("churn", ProcessInfo.processInfo.environment["PS_TEST_STATUS_CHURN"]),
                ("gap", ProcessInfo.processInfo.environment["PS_TEST_STATUS_GAP"]),
            ].compactMap { name, session in session.map { (name, $0) } }
            if fixtures.count == 3 {
                for (name, session) in fixtures {
                    let controller = makeController()
                    controller.preset(session: session, windowIndex: 0)
                    let tab = TerminalTab(controller: controller, name: name, group: session, number: nextTabNumber)
                    controller.onExit = { closeTab(id: tab.id) }
                    insertTab(tab)
                }
                selectedTab = tabs.first?.id
                return
            }
        }
        let records = store.savedTabs[host.id.uuidString] ?? []
        guard !records.isEmpty else {
            addTab()
            return
        }
        for record in TabRecord.grouped(records) {
            tabs.append(makeTab(from: record))
        }
        selectedTab = tabs.first?.id
    }

    private func consumePendingTarget() {
        guard let target = router.pending, target.hostID == host.id else { return }
        router.pending = nil
        guard let session = target.session else { return }
        if target.backend == "herdr" {
            openHerdrSessionInNewTab(session: .local(session), workspaceID: target.workspaceID)
        } else {
            openWindowInNewTab(session: session, windowIndex: target.windowIndex, windowID: target.windowID)
        }
    }

    private func openHerdrSessionInNewTab(session: HerdrServer, workspaceID: String?) {
        if let tab = tabs.first(where: { $0.controller.herdrTarget?.session.key == session.key }) {
            selectedTab = tab.id
            Task {
                if let workspaceID {
                    await tab.controller.focusHerdrWorkspace(workspaceID)
                } else {
                    _ = await tab.controller.showOwnHerdr()
                }
            }
            return
        }
        let controller = makeController()
        controller.presetHerdr(session: session, workspaceID: workspaceID)
        if session.machine != nil { controller.bridge.skipPermissions = nil }
        let tab = TerminalTab(controller: controller, group: "Shells", number: nextTabNumber)
        controller.onExit = { closeTab(id: tab.id) }
        insertTab(tab)
        selectedTab = tab.id
        persistTabs()
    }

    private func closeTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        Task { await tab.controller.stop() }
        tabs.removeAll { $0.id == id }
        tabStatuses[id] = nil
        lastTabStatus[id] = nil
        tabQuickReplies[id] = nil
        tabAgentRunning[id] = nil
        unseenFinished.remove(id)
        tabResolver.forget(key: id.uuidString)
        if selectedTab == id {
            selectedTab = tabs.last?.id
        }
        persistTabs()
        if tabs.isEmpty {
            dismiss()
        }
    }

    private func insertTab(_ tab: TerminalTab) {
        let index = tabs.lastIndex { $0.group == tab.group }.map { $0 + 1 } ?? tabs.endIndex
        tabs.insert(tab, at: index)
    }

    private func moveTab(_ id: UUID, _ group: String, _ after: UUID?) {
        guard let source = tabs.firstIndex(where: { $0.id == id }) else { return }
        var tab = tabs.remove(at: source)
        tab.group = group
        let destination =
            after.flatMap { target in tabs.firstIndex(where: { $0.id == target }).map { $0 + 1 } }
            ?? tabs.lastIndex(where: { $0.group == group }).map { $0 + 1 }
            ?? tabs.endIndex
        tabs.insert(tab, at: destination)
        persistTabs()
    }

    private var currentRecords: [TabRecord] {
        tabs.map(record(for:))
    }

    private func record(for tab: TerminalTab) -> TabRecord {
        let target = tab.controller.tmuxTarget
        let herdr = tab.controller.herdrTarget
        return TabRecord(
            name: tab.name,
            tmuxSession: target?.session,
            windowIndex: target?.windowIndex,
            number: tab.number,
            windowName: tab.tmuxWindowName,
            windowID: target?.windowID,
            tabGroup: tab.group,
            herdrSession: herdr.map { $0.session.machine?.session ?? $0.session.key },
            herdrWorkspaceID: herdr?.workspaceID,
            herdrMachine: herdr?.session.machine
        )
    }

    private func persistTabs() {
        guard !herdrOnly else { return }
        let records = currentRecords
        if store.savedTabs[host.id.uuidString] != records {
            store.savedTabs[host.id.uuidString] = records
        }
    }

    private func makeTab(from record: TabRecord) -> TerminalTab {
        let controller = makeController()
        if let session = record.tmuxSession {
            controller.preset(session: session, windowIndex: record.windowIndex, windowID: record.windowID)
        } else if let server = record.herdrServer {
            controller.presetHerdr(session: server, workspaceID: record.herdrWorkspaceID)
            if server.machine != nil { controller.bridge.skipPermissions = nil }
        } else {
            controller.presetPlain()
        }
        let tab = TerminalTab(
            controller: controller,
            name: record.name,
            tmuxWindowName: record.windowName,
            group: record.groupName,
            number: record.number ?? nextTabNumber
        )
        controller.onExit = { closeTab(id: tab.id) }
        return tab
    }

    private func reconcileTabs() {
        guard !herdrOnly else { return }
        let records = TabRecord.grouped(store.savedTabs[host.id.uuidString] ?? [])
        guard !tabs.isEmpty, !records.isEmpty, records != currentRecords else { return }
        var remaining = tabs
        var reconciled: [TerminalTab] = []
        for record in records {
            if let index = remaining.firstIndex(where: { tabMatches($0, record) }) {
                var tab = remaining.remove(at: index)
                tab.name = record.name
                if tab.tmuxWindowName == nil { tab.tmuxWindowName = record.windowName }
                tab.group = record.groupName
                reconciled.append(tab)
            } else {
                reconciled.append(makeTab(from: record))
            }
        }
        for tab in remaining {
            Task { await tab.controller.stop() }
            tabStatuses[tab.id] = nil
            lastTabStatus[tab.id] = nil
            tabQuickReplies[tab.id] = nil
            tabAgentRunning[tab.id] = nil
            unseenFinished.remove(tab.id)
            tabResolver.forget(key: tab.id.uuidString)
        }
        tabs = reconciled
        if !tabs.contains(where: { $0.id == selectedTab }) {
            selectedTab = tabs.first?.id
        }
        for tab in tabs {
            tab.controller.bridge.setLive(tab.id == selectedTab)
        }
    }

    private func tabMatches(_ tab: TerminalTab, _ record: TabRecord) -> Bool {
        let target = tab.controller.tmuxTarget
        if let session = record.tmuxSession {
            guard target?.session == session else { return false }
            if let id = record.windowID, let targetID = target?.windowID { return id == targetID }
            return target?.windowIndex == record.windowIndex
        }
        if let server = record.herdrServer {
            return tab.controller.herdrTarget?.session.key == server.key
        }
        guard let number = record.number else { return false }
        return target == nil && tab.controller.herdrTarget == nil && tab.number == number
    }

    private func refreshTmuxMetadata() async {
        let targets: [(id: String, target: String)] = tabs.compactMap { tab in
            guard tab.controller.phase == .attached, let clone = tab.controller.tmuxCloneTarget else { return nil }
            return (tab.id.uuidString, clone)
        }
        guard !targets.isEmpty,
            let runner = tabs.first(where: { $0.controller.phase == .attached })?.controller,
            let output = await runner.run(Tmux.batchPaneMetadataCommand(targets: targets))
        else { return }
        let metadataByID = Tmux.parseBatchPaneMetadata(output)
        for tab in tabs {
            guard let metadata = metadataByID[tab.id.uuidString] else { continue }
            tab.controller.applyTmuxPaneMetadata(metadata)
            let running = !Tmux.isInteractiveShell(metadata.command)
            if tabAgentRunning[tab.id] != running { tabAgentRunning[tab.id] = running }
            if let currentIndex = tabs.firstIndex(where: { $0.id == tab.id }),
                !Tmux.isPlaceholderWindowName(metadata.windowName)
            {
                let nextName = Tmux.liveWindowName(
                    terminalTitle: tab.controller.bridge.terminalTitle,
                    windowName: metadata.windowName,
                    agentRunning: running
                )
                if tabs[currentIndex].tmuxWindowName != nextName {
                    tabs[currentIndex].tmuxWindowName = nextName
                }
            }
        }
    }

    private func pollTabs(refreshMetadata: Bool = true) async {
        let recordsBeforePoll = currentRecords
        if refreshMetadata {
            await refreshTmuxMetadata()
        }
        var samples: [AgentActivityTracker.Sample] = []
        for tab in tabs {
            guard let sample = await pollTab(tab, allowHerdrNetwork: true) else { continue }
            samples.append(sample)
        }
        let transitions = tabTracker.update(samples)
        if currentRecords != recordsBeforePoll { persistTabs() }
        guard UserDefaults.standard.bool(forKey: AppSettings.agentNotifyKey) else { return }
        for transition in transitions {
            if let selectedTab, transition.key == "tab-\(selectedTab.uuidString)" { continue }
            if monitor.hasHookPush(hostID: host.id),
                tabs.contains(where: { "tab-\($0.id.uuidString)" == transition.key && $0.controller.tmuxTarget != nil })
            {
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = transition.status == .waiting ? "Agent needs input" : "Agent finished"
            content.body = transition.title
            content.sound = .default
            content.userInfo = ["hostID": host.id.uuidString]
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(
                    identifier: "\(transition.key)-\(Date().timeIntervalSince1970)",
                    content: content,
                    trigger: nil
                ))
        }
    }

    private func pollSelectedTab() async {
        guard let tab = tabs.first(where: { $0.id == selectedTab }) else { return }
        _ = await pollTab(tab, allowHerdrNetwork: false)
    }

    private func pollTab(_ tab: TerminalTab, allowHerdrNetwork: Bool) async -> AgentActivityTracker.Sample? {
        let text: String
        let agentRunning: Bool?
        if tab.controller.isTmuxAttached {
            guard tab.controller.phase == .attached else { return nil }
            text = tab.controller.bridge.visibleText()
            agentRunning = tabAgentRunning[tab.id]
            if let currentIndex = tabs.firstIndex(where: { $0.id == tab.id }),
                let currentName = tabs[currentIndex].tmuxWindowName
            {
                let nextName = Tmux.liveWindowName(
                    terminalTitle: tab.controller.bridge.terminalTitle,
                    windowName: currentName,
                    agentRunning: agentRunning == true
                )
                if tabs[currentIndex].tmuxWindowName != nextName {
                    tabs[currentIndex].tmuxWindowName = nextName
                }
            }
        } else if tab.controller.isHerdrAttached {
            guard allowHerdrNetwork, !tab.controller.herdr.switcherOpen else { return nil }
            guard let snapshot = await tab.controller.currentHerdrSnapshot() else { return nil }
            let status = snapshot.workspaces.first { $0.id == snapshot.focusedWorkspaceID }?.status.tabStatus
            updateTabStatus(tab, status: status)
            if tab.id == selectedTab, let target = tab.controller.herdrTarget, let workspaceID = target.workspaceID,
                let session = tab.controller.herdrServer?.localSession
            {
                monitor.visibleWindowKey = SessionMonitor.herdrWorkspaceKey(
                    hostID: host.id, session: session, workspaceID: workspaceID)
                monitor.markHerdrSeen(
                    hostID: host.id,
                    session: session,
                    paneIDs: snapshot.agents.filter { $0.workspaceID == workspaceID }.map(\.paneID)
                )
            }
            return nil
        } else {
            text = tab.controller.bridge.visibleText()
            agentRunning = nil
        }
        let status = tabResolver.resolve(key: tab.id.uuidString, text: text, agentRunning: agentRunning)
        updateTabStatus(tab, status: status)
        let replies = status == .waiting ? AgentQuickReply.options(in: text) : []
        if (tabQuickReplies[tab.id] ?? []) != replies {
            tabQuickReplies[tab.id] = replies
        }
        guard let status, !tab.controller.isMultiplexerAttached else { return nil }
        return .init(
            key: "tab-\(tab.id.uuidString)",
            title: "\(host.name) \(tabLabel(tab))",
            status: status
        )
    }

    private func updateTabStatus(_ tab: TerminalTab, status: AgentStatus?) {
        let previous = lastTabStatus[tab.id]
        if tabStatuses[tab.id] != status { tabStatuses[tab.id] = status }
        if let status, lastTabStatus[tab.id] != status { lastTabStatus[tab.id] = status }
        if tab.id == selectedTab {
            clearUnseen(tab)
            monitor.visibleWindowKey = tmuxKey(tab)
        } else if status == .idle, previous == .busy || previous == .waiting {
            markUnseen(tab)
        }
        if status == .waiting, previous != .waiting, tab.id != selectedTab, tab.controller.isTmuxAttached,
            UserDefaults.standard.bool(forKey: AppSettings.agentNotifyKey),
            let key = tmuxKey(tab), monitor.shouldNotify(key: key)
        {
            notifyNeedsInput(tab)
        }
    }

    private func notifyNeedsInput(_ tab: TerminalTab) {
        guard let target = tab.controller.tmuxTarget, !monitor.hasHookPush(hostID: host.id) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Agent needs input"
        content.body = "\(host.name) \(tabLabel(tab))"
        content.sound = .default
        var info: [String: Any] = ["hostID": host.id.uuidString, "session": target.session]
        if let windowIndex = target.windowIndex { info["windowIndex"] = windowIndex }
        content.userInfo = info
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: "needs-input-\(tab.id)-\(Date().timeIntervalSince1970)",
                content: content,
                trigger: nil
            ))
    }

    private var tabShortcuts: some View {
        ZStack {
            ForEach(Array(tabs.prefix(9).enumerated()), id: \.element.id) { index, tab in
                Button("") { selectedTab = tab.id }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
            Button("") { if let selectedTab { closeTab(id: selectedTab) } }
                .keyboardShortcut("w", modifiers: .command)
            Button("") { activeController?.findVisible = true }
                .keyboardShortcut("f", modifiers: .command)
            Button("") { activeController?.composerVisible.toggle() }
                .keyboardShortcut("j", modifiers: .command)
            Button("") { cycleTab(by: -1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("") { cycleTab(by: 1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("") { setHerdrFocus(!herdrFocus) }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
            if herdrFocus {
                Button("") { showHerdrSwitcher = true }
                    .keyboardShortcut("k", modifiers: .command)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func cycleTab(by delta: Int) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == selectedTab }) else { return }
        selectedTab = tabs[(index + delta + tabs.count) % tabs.count].id
    }

    private var collapsedTabGroupsKey: String {
        "\(AppSettings.collapsedTabGroupsKeyPrefix).\(host.id.uuidString)"
    }

    private func loadCollapsedTabGroups() {
        guard !loadedCollapsedTabGroups else { return }
        loadedCollapsedTabGroups = true
        collapsedTabGroups = Set(UserDefaults.standard.stringArray(forKey: collapsedTabGroupsKey) ?? [])
    }

    private func saveCollapsedTabGroups() {
        UserDefaults.standard.set(collapsedTabGroups.sorted(), forKey: collapsedTabGroupsKey)
    }

    private func renameTab(id: UUID, name: String) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        tabs[index].name = trimmed.isEmpty ? nil : trimmed
        persistTabs()
    }

    private var nextTabNumber: Int {
        (tabs.map(\.number).max() ?? 0) + 1
    }

    private func tabLabel(_ tab: TerminalTab) -> String {
        tab.name ?? tab.tmuxWindowName
            ?? tab.controller.herdrTarget.map {
                $0.session.machine?.label ?? ($0.session.key == "default" ? "herdr" : $0.session.key)
            }
            ?? "\(tab.number)"
    }

    private func applyRename() {
        guard let id = renamingTab,
            let index = tabs.firstIndex(where: { $0.id == id })
        else { return }
        let trimmed = renameText.trimmingCharacters(in: .whitespaces)
        tabs[index].name = trimmed.isEmpty ? nil : trimmed
        renamingTab = nil
        persistTabs()
    }

    private func tmuxKey(_ tab: TerminalTab) -> String? {
        guard let target = tab.controller.tmuxTarget, let index = target.windowIndex else { return nil }
        return SessionMonitor.windowKey(hostID: host.id, session: target.session, windowIndex: index)
    }

    private func isUnseen(_ tab: TerminalTab) -> Bool {
        if unseenFinished.contains(tab.id) { return true }
        guard let key = tmuxKey(tab) else { return false }
        return monitor.unseenFinished.contains(key)
    }

    private func markUnseen(_ tab: TerminalTab) {
        if let target = tab.controller.tmuxTarget, let index = target.windowIndex {
            monitor.markFinished(hostID: host.id, session: target.session, windowIndex: index)
        } else {
            unseenFinished.insert(tab.id)
        }
        promoteTab(id: tab.id)
    }

    private func clearUnseen(_ tab: TerminalTab) {
        unseenFinished.remove(tab.id)
        if let target = tab.controller.tmuxTarget, let index = target.windowIndex {
            monitor.markSeen(hostID: host.id, session: target.session, windowIndex: index)
        }
    }

    private func promoteTab(id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }),
            let first = tabs.firstIndex(where: { $0.group == tabs[index].group }), index > first
        else { return }
        tabs.move(fromOffsets: IndexSet(integer: index), toOffset: first)
        persistTabs()
    }

    private var snippetPicker: some View {
        NavigationStack {
            List {
                ForEach(terminalSnippets) { snippet in
                    Button {
                        activeController?.sendText(snippet.command + "\n")
                        showSnippets = false
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snippet.name)
                                .foregroundStyle(.primary)
                            Text(snippet.command)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", role: .destructive) {
                            store.snippets.removeAll { $0.id == snippet.id }
                        }
                        Button("Edit") {
                            editingSnippet = snippet
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button("Edit") { editingSnippet = snippet }
                        Button("Delete", role: .destructive) {
                            store.snippets.removeAll { $0.id == snippet.id }
                        }
                    }
                }
            }
            .navigationTitle("Snippets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        addingSnippet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .overlay {
                if terminalSnippets.isEmpty {
                    ContentUnavailableView {
                        Label("No snippets", systemImage: "text.badge.plus")
                    } description: {
                        Text("Tap + to save a command. Tapping a snippet types it into the terminal.")
                    } actions: {
                        Button("Add Snippet") { addingSnippet = true }
                    }
                }
            }
            .sheet(isPresented: $addingSnippet) {
                SnippetFormView(snippet: nil)
            }
            .sheet(item: $editingSnippet) { snippet in
                SnippetFormView(snippet: snippet)
            }
            .themedScreen()
        }
        .presentationDetents([.medium, .large])
    }

    private var terminalSnippets: [Snippet] {
        store.snippets
            .filter { $0.runMode == .typeIntoTerminal && ($0.hostID == nil || $0.hostID == host.id) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }
}

struct TmuxJumpSheet: View {
    private enum Prompt: Identifiable {
        case renameSession(String)
        case renameWindow(session: String, index: Int)
        case renameTab(UUID)

        var id: String {
            switch self {
            case .renameSession(let name): "rs-\(name)"
            case .renameWindow(let session, let index): "rw-\(session)-\(index)"
            case .renameTab(let id): "rt-\(id.uuidString)"
            }
        }

        var title: String {
            switch self {
            case .renameSession: "Rename session"
            case .renameWindow: "Rename window"
            case .renameTab: "Rename tab"
            }
        }
    }

    private enum KillTarget {
        case session(String)
        case window(session: String, index: Int, name: String)

        var confirmTitle: String {
            switch self {
            case .session(let name):
                "Delete tmux session \(name)? Kills all its windows."
            case .window(_, _, let name):
                "Delete window \(name)? Kills its shell."
            }
        }
    }

    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var sessions: [TmuxSession] = []
    @State private var windowsBySession: [String: [WindowDashboardItem]] = [:]
    @State private var expandedSessions: Set<String> = []
    @State private var loaded = false
    @State private var creatingSession = false
    @State private var creatingWindow: String?
    @State private var windowFailure: String?
    @State private var prompt: Prompt?
    @State private var promptText = ""
    @State private var killTarget: KillTarget?
    @State private var query = ""
    @State private var searchPresented = false
    @State private var detent = PresentationDetent.large
    @AppStorage(AppSettings.tmuxTabsExpandedKey) private var tabsExpanded = true
    @AppStorage(AppSettings.uiScaleKey) private var uiScale = 1.0

    let controller: ConnectionController?
    var tabItems: [TabJumpItem] = []
    var hostName = "host"
    var orderKey: String?
    var onSelectTab: ((UUID, String?) -> Void)?
    var onAddTab: (() -> Void)?
    var onOpenWindowInNewTab: ((String, Int?, String?, String?) -> Void)?
    var onRenameSession: ((String, String) -> Void)?
    var onRenameTab: ((UUID, String) -> Void)?
    var onCloseTab: ((UUID) -> Void)?
    var onMoveTab: ((UUID, String, UUID?) -> Void)?

    private var attached: Bool {
        controller?.isTmuxAttached ?? false
    }

    private var currentSession: String? {
        controller?.tmuxTarget?.session
    }

    private var expandedSessionsKey: String? {
        orderKey.map { "\(AppSettings.tmuxExpandedSessionsKeyPrefix).\($0)" }
    }

    var body: some View {
        ObservingController(controller: controller) { connection in
            switcher(phase: connection?.phase ?? .idle)
        }
    }

    private func switcher(phase: ConnectionController.Phase) -> some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabsPanel
                sectionHeader(
                    "Tmux · on \(hostLabel)", action: "+ Session", identifier: "tmux-new-session",
                    enabled: phase.canListSessions
                ) {
                    creatingSession = true
                }
                List {
                    Section {
                        SessionConnectionNotice(phase: phase)
                        if phase.canListSessions, filteredSessions.isEmpty, loaded {
                            Text(query.isEmpty ? "No tmux sessions found" : "No matches")
                                .font(PocketshellTheme.mono(11))
                                .foregroundStyle(PocketshellTheme.muted)
                                .listRowBackground(Color.clear)
                        }
                        ForEach(filteredSessions) { session in
                            DisclosureGroup(isExpanded: expandedBinding(session.name)) {
                                ForEach(filteredWindows(in: session)) { item in
                                    Button {
                                        selectOrOpenWindow(item, session: session.name)
                                    } label: {
                                        windowRow(item, session: session.name)
                                    }
                                    .accessibilityIdentifier("tmux-window-\(session.name)-\(item.window.index)")
                                    .contextMenu {
                                        Button("Open in New Tab") {
                                            selectOrOpenWindow(item, session: session.name)
                                        }
                                        Button("Attach to Current Tab") {
                                            jump(
                                                toSession: session.name,
                                                windowIndex: item.window.index,
                                                windowID: item.window.windowID)
                                        }
                                        Button("Rename…") {
                                            promptText = item.window.name
                                            prompt = .renameWindow(session: session.name, index: item.window.index)
                                        }
                                        Button("Delete", role: .destructive) {
                                            killTarget = .window(
                                                session: session.name, index: item.window.index, name: item.window.name)
                                        }
                                    }
                                    .swipeActions(edge: .trailing) {
                                        Button("Delete", role: .destructive) {
                                            killTarget = .window(
                                                session: session.name, index: item.window.index, name: item.window.name)
                                        }
                                    }
                                    .swipeActions(edge: .leading) {
                                        Button("Rename") {
                                            promptText = item.window.name
                                            prompt = .renameWindow(session: session.name, index: item.window.index)
                                        }
                                        .tint(.blue)
                                    }
                                    .listRowBackground(
                                        item.status == .waiting ? PocketshellTheme.accentTint : PocketshellTheme.surface
                                    )
                                }
                                .onMove { from, to in
                                    moveWindows(session: session.name, from: from, to: to)
                                }
                            } label: {
                                HStack(spacing: 7) {
                                    Text(session.name)
                                        .font(PocketshellTheme.mono(12.5, weight: .bold))
                                    Text(CountLabel.windows(session.windows))
                                        .font(PocketshellTheme.mono(9))
                                        .foregroundStyle(PocketshellTheme.muted)
                                }
                                .contextMenu {
                                    Button("Attach") {
                                        jump(toSession: session.name, windowIndex: nil, windowID: nil)
                                    }
                                    Button("Rename…") {
                                        promptText = session.name
                                        prompt = .renameSession(session.name)
                                    }
                                    Button("Delete", role: .destructive) {
                                        killTarget = .session(session.name)
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    Button("Delete", role: .destructive) {
                                        killTarget = .session(session.name)
                                    }
                                }
                                .swipeActions(edge: .leading) {
                                    Button("Rename") {
                                        promptText = session.name
                                        prompt = .renameSession(session.name)
                                    }
                                    .tint(.blue)
                                }
                            }
                            .accessibilityIdentifier("tmux-session-\(session.name)")
                            .listRowBackground(PocketshellTheme.secondarySurface)
                            if query.isEmpty, expandedSessions.contains(session.name) {
                                newWindowButton(session.name)
                            }
                        }
                        .onMove { from, to in
                            guard query.isEmpty, from.allSatisfy({ $0 < sessions.count }) else { return }
                            sessions.move(fromOffsets: from, toOffset: min(to, sessions.count))
                            if let orderKey {
                                store.sessionOrder[orderKey] = sessions.map(\.name)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("Switcher")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $query,
                isPresented: $searchPresented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search tabs, sessions, windows"
            )
            .presentationDetents([.medium, .large], selection: $detent)
            .presentationDragIndicator(.visible)
            .task(id: phase.canListSessions) {
                if phase.canListSessions {
                    await load()
                } else {
                    sessions = []
                    windowsBySession = [:]
                    loaded = false
                }
            }
            .onAppear {
                #if targetEnvironment(macCatalyst)
                    searchPresented = true
                #endif
            }
            .sheet(isPresented: $creatingSession) {
                if let controller {
                    TmuxCreateSheet(controller: controller, hostName: hostName, sessions: sessions) { name in
                        creatingSession = false
                        onOpenWindowInNewTab?(name, nil, nil, name)
                        dismiss()
                    }
                }
            }
            .alert(
                "Could not create window",
                isPresented: Binding(
                    get: { windowFailure != nil }, set: { if !$0 { windowFailure = nil } }
                )
            ) {
                Button("OK") {}
            } message: {
                Text(windowFailure ?? "")
            }
            .alert(prompt?.title ?? "", isPresented: promptShown) {
                TextField("name", text: $promptText)
                Button("OK") { applyPrompt() }
                Button("Cancel", role: .cancel) { prompt = nil }
            }
            .alert(killTarget?.confirmTitle ?? "", isPresented: killShown) {
                Button("Delete", role: .destructive) { applyKill() }
                Button("Cancel", role: .cancel) { killTarget = nil }
            }
            .paperScreen()
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func newWindowButton(_ session: String) -> some View {
        Button {
            guard let controller, creatingWindow == nil else { return }
            creatingWindow = session
            Task {
                defer { creatingWindow = nil }
                do {
                    try await controller.createTmuxWindow(in: session)
                } catch {
                    windowFailure = "Check \(session) and the connection before trying again."
                }
                await load()
            }
        } label: {
            HStack {
                Label("New window in \(session)", systemImage: "plus")
                    .font(PocketshellTheme.mono(12, weight: .semibold))
                    .foregroundStyle(PocketshellTheme.accent)
                Spacer()
                if creatingWindow == session { ProgressView() }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("new window in \(session)")
        .accessibilityIdentifier("tmux-new-window-\(session)")
        .buttonStyle(.plain)
        .disabled(creatingWindow != nil)
        .padding(.leading, 20)
    }

    private var tabsPanel: some View {
        VStack(spacing: 0) {
            sectionHeader(
                "Tabs", expanded: $tabsExpanded, action: "+ Tab", identifier: "switcher-new-tab",
                enabled: controller != nil
            ) {
                onAddTab?()
            }
            if tabsExpanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(filteredTabGroups) { group in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(group.name.uppercased())
                                    .font(PocketshellTheme.mono(11, weight: .bold))
                                    .foregroundStyle(PocketshellTheme.tabGroupHeading)
                                    .accessibilityIdentifier("tab-group-\(group.name)")
                                HStack(alignment: .top, spacing: 10) {
                                    ForEach(group.items) { item in
                                        TimelineView(.periodic(from: .now, by: 2)) { _ in tabCard(item) }
                                            .draggable(item.id.uuidString)
                                            .dropDestination(for: String.self) { identifiers, _ in
                                                guard let source = identifiers.first.flatMap(UUID.init(uuidString:)),
                                                    source != item.id
                                                else { return false }
                                                onMoveTab?(source, group.name, item.id)
                                                return true
                                            }
                                            .contextMenu {
                                                Button("Rename…") {
                                                    promptText = item.label
                                                    prompt = .renameTab(item.id)
                                                }
                                                Button("Close", role: .destructive) {
                                                    onCloseTab?(item.id)
                                                }
                                            }
                                    }
                                }
                                .padding(6)
                                .background(PocketshellTheme.secondarySurface)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .dropDestination(for: String.self) { identifiers, _ in
                                    guard let source = identifiers.first.flatMap(UUID.init(uuidString:)) else {
                                        return false
                                    }
                                    onMoveTab?(source, group.name, nil)
                                    return true
                                }
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
                .padding(.leading, 16)
            }
        }
        .padding(.bottom, 8)
    }

    private var hostLabel: String {
        hostName
    }

    private var filteredTabItems: [TabJumpItem] {
        guard !query.isEmpty else { return tabItems }
        return tabItems.filter { item in
            [item.label, item.preview(), item.record.tmuxSession ?? "", item.group]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var filteredTabGroups: [TabJumpGroup] {
        var groups: [TabJumpGroup] = []
        for item in filteredTabItems {
            if let index = groups.firstIndex(where: { $0.name == item.group }) {
                groups[index] = TabJumpGroup(name: item.group, items: groups[index].items + [item])
            } else {
                groups.append(TabJumpGroup(name: item.group, items: [item]))
            }
        }
        return groups
    }

    private var filteredSessions: [TmuxSession] {
        guard !query.isEmpty else { return sessions }
        return sessions.filter { session in
            session.name.localizedCaseInsensitiveContains(query) || !filteredWindows(in: session).isEmpty
        }
    }

    private func filteredWindows(in session: TmuxSession) -> [WindowDashboardItem] {
        let items = windowsBySession[session.name] ?? []
        guard !query.isEmpty, !session.name.localizedCaseInsensitiveContains(query) else { return items }
        return items.filter { item in
            [item.window.name, item.window.title ?? "", item.preview, item.status.label]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func sectionHeader(
        _ title: String, expanded: Binding<Bool>? = nil, action: String, identifier: String, enabled: Bool,
        perform: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title.uppercased())
                .font(PocketshellTheme.mono(9, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(PocketshellTheme.muted)
            Rectangle().fill(PocketshellTheme.divider).frame(height: 1)
                .layoutPriority(-1)
            if let expanded {
                Button {
                    expanded.wrappedValue.toggle()
                } label: {
                    Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(PocketshellTheme.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("toggle-tabs")
            }
            Button(action: perform) {
                Text(action)
                    .fixedSize()
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .font(PocketshellTheme.mono(12, weight: .bold))
            .foregroundStyle(PocketshellTheme.accent)
            .disabled(!enabled)
            .accessibilityIdentifier(identifier)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
    }

    private func tabCard(_ item: TabJumpItem) -> some View {
        let preview = item.preview()
        return Button {
            onSelectTab?(item.id, nil)
            dismiss()
        } label: {
            VStack(spacing: 0) {
                Text(preview.isEmpty ? item.record.previewPlaceholder : preview)
                    .font(PocketshellTheme.mono(7.5))
                    .foregroundStyle(Color(hexRGB: "D7DBDF"))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
                    .padding(7)
                    .background(Color(hexRGB: "101214"))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(item.status?.chromeColor ?? PocketshellTheme.faint)
                            .frame(width: 6, height: 6)
                        Text(item.label)
                            .font(PocketshellTheme.mono(10, weight: .bold))
                            .foregroundStyle(PocketshellTheme.ink)
                            .lineLimit(1)
                    }
                    Text(item.record.attachmentLabel)
                        .font(PocketshellTheme.mono(8))
                        .foregroundStyle(PocketshellTheme.muted)
                        .lineLimit(uiScale > 1 ? 2 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(7)
                .background(PocketshellTheme.surface)
            }
            .frame(width: uiScale > 1 ? 160 : 128)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(
                        item.selected ? PocketshellTheme.accent : PocketshellTheme.border,
                        lineWidth: item.selected ? 1.5 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.label), \(item.record.attachmentDescription)")
        .accessibilityValue(preview.isEmpty ? TabRecord.noPreview : preview)
        .accessibilityIdentifier("switcher-tab-\(item.label)")
    }

    private func windowRow(_ item: WindowDashboardItem, session: String) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(item.status.chromeColor)
                .frame(width: 7, height: 7)
                .shadow(color: item.status == .waiting ? item.status.chromeColor.opacity(0.4) : .clear, radius: 4)
            Text("\(item.window.index): \(item.window.shownName)")
                .font(PocketshellTheme.mono(12, weight: .semibold))
                .foregroundStyle(PocketshellTheme.body)
                .lineLimit(1)
            if item.window.title != nil, !Tmux.isPlaceholderWindowName(item.window.name) {
                Text(item.window.name)
                    .font(PocketshellTheme.mono(10))
                    .foregroundStyle(PocketshellTheme.muted)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            Text(item.status.label)
                .font(PocketshellTheme.mono(10))
                .foregroundStyle(item.status.chromeTextColor)
            Spacer()
            if let tab = attachedTab(
                session: session, windowIndex: item.window.index, windowID: item.window.windowID)
            {
                Text("IN \"\(tab.label.uppercased())\"")
                    .font(PocketshellTheme.mono(8.5, weight: .bold))
                    .lineLimit(uiScale > 1 ? 1 : nil)
                    .foregroundStyle(item.status == .waiting ? PocketshellTheme.accentDark : PocketshellTheme.muted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(item.status == .waiting ? PocketshellTheme.accentTint : PocketshellTheme.surface)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule().stroke(
                            item.status == .waiting ? PocketshellTheme.accentBorder : PocketshellTheme.border))
            } else {
                Text("OPEN IN NEW TAB ›")
                    .font(PocketshellTheme.mono(11, weight: .bold))
                    .fixedSize()
                    .foregroundStyle(PocketshellTheme.accent)
            }
        }
        .contentShape(Rectangle())
    }

    private func attachedTab(session: String, windowIndex: Int, windowID: String?) -> TabJumpItem? {
        tabItems.first {
            guard $0.record.tmuxSession == session else { return false }
            if let windowID, let tabWindowID = $0.record.windowID { return tabWindowID == windowID }
            return $0.record.windowIndex == windowIndex
        }
    }

    private func selectOrOpenWindow(_ item: WindowDashboardItem, session: String) {
        if let tab = attachedTab(
            session: session, windowIndex: item.window.index, windowID: item.window.windowID)
        {
            onSelectTab?(tab.id, item.window.name)
        } else {
            onOpenWindowInNewTab?(session, item.window.index, item.window.windowID, item.window.name)
        }
        dismiss()
    }

    private var promptShown: Binding<Bool> {
        Binding(
            get: { prompt != nil },
            set: { if !$0 { prompt = nil } }
        )
    }

    private var killShown: Binding<Bool> {
        Binding(
            get: { killTarget != nil },
            set: { if !$0 { killTarget = nil } }
        )
    }

    private func applyPrompt() {
        guard let prompt else { return }
        self.prompt = nil
        let name = promptText.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let controller = controller
        switch prompt {
        case .renameSession(let old):
            let name = Tmux.normalizedSessionName(name)
            Task {
                guard await controller?.renameTmuxSession(from: old, to: name) == true else { return }
                if let orderKey, var saved = store.sessionOrder[orderKey], let index = saved.firstIndex(of: old) {
                    saved[index] = name
                    store.sessionOrder[orderKey] = saved
                }
                onRenameSession?(old, name)
                await load()
            }
        case .renameWindow(let session, let index):
            Task {
                await controller?.renameTmuxWindow(session: session, windowIndex: index, name: name)
                await load()
            }
        case .renameTab(let id):
            onRenameTab?(id, name)
        }
    }

    private func applyKill() {
        guard let killTarget else { return }
        self.killTarget = nil
        let controller = controller
        switch killTarget {
        case .session(let name):
            let isCurrent = name == currentSession
            Task {
                await controller?.killTmuxSession(named: name)
                if isCurrent {
                    dismiss()
                } else {
                    await load()
                }
            }
        case .window(let session, let index, _):
            Task {
                await controller?.killTmuxWindow(session: session, windowIndex: index)
                await load()
            }
        }
    }

    private func jump(toSession session: String, windowIndex: Int?, windowID: String? = nil) {
        let controller = controller
        Task { await controller?.jump(toSession: session, windowIndex: windowIndex, windowID: windowID) }
        dismiss()
    }

    private func moveWindows(session: String, from: IndexSet, to: Int) {
        var items = windowsBySession[session] ?? []
        guard let first = from.first, from.count == 1, first < items.count else { return }
        let dest = min(max(to, 0), items.count)
        let indexes = items.map(\.window.index)
        guard dest != first, dest != first + 1 else { return }
        items.move(fromOffsets: from, toOffset: dest)
        windowsBySession[session] = items
        let controller = controller
        Task {
            await controller?.reorderTmuxWindows(session: session, indexes: indexes, fromOffset: first, toOffset: dest)
            await load()
        }
    }

    private func tabStatusColor(_ status: AgentStatus) -> Color {
        switch status {
        case .busy: PocketshellTheme.busy
        case .waiting: PocketshellTheme.waiting
        case .idle: PocketshellTheme.idle
        }
    }

    private func expandedBinding(_ name: String) -> Binding<Bool> {
        Binding(
            get: { !query.isEmpty || expandedSessions.contains(name) },
            set: { expanded in
                guard query.isEmpty else { return }
                if expanded {
                    expandedSessions.insert(name)
                } else {
                    expandedSessions.remove(name)
                }
                if let expandedSessionsKey {
                    UserDefaults.standard.set(expandedSessions.sorted(), forKey: expandedSessionsKey)
                }
            }
        )
    }

    private func load() async {
        guard let controller else {
            loaded = true
            return
        }
        var list = await controller.tmuxSessions()
        if let orderKey, let saved = store.sessionOrder[orderKey] {
            list = Tmux.orderSessions(list, by: saved)
        }
        guard !Task.isCancelled else { return }
        sessions = list
        if let expandedSessionsKey,
            let saved = UserDefaults.standard.stringArray(forKey: expandedSessionsKey)
        {
            expandedSessions = Set(saved)
        } else if expandedSessions.isEmpty {
            let initial = currentSession ?? sessions.first { $0.attached }?.name ?? sessions.first?.name
            if let initial {
                expandedSessions = [initial]
            }
        }
        let names = list.map(\.name)
        let order = names.filter(expandedSessions.contains) + names.filter { !expandedSessions.contains($0) }
        await WindowDashboardItem.load(order, using: controller.dashboardItems) { windowsBySession[$0] = $1 }
        loaded = true
    }
}

private extension ToolbarContent {
    @ToolbarContentBuilder
    func withoutGlass() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

private struct ObservingController<Content: View>: View {
    let controller: ConnectionController?
    @ViewBuilder let content: (ConnectionController?) -> Content

    var body: some View {
        if let controller {
            Observed(controller: controller, content: content)
        } else {
            content(nil)
        }
    }

    private struct Observed: View {
        @ObservedObject var controller: ConnectionController
        let content: (ConnectionController?) -> Content

        var body: some View {
            content(controller)
        }
    }
}

struct HerdrFocusControls: View {
    @ObservedObject var state: HerdrState
    let onSwitcher: () -> Void
    let onExit: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let band = insets.top >= 44 ? Axis.horizontal : insets.trailing >= 44 ? .vertical : .horizontal
            let layout =
                band == .horizontal ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
            layout {
                button("square.stack.3d.up", label: "Herdr switcher", id: "herdr-focus-switcher", action: onSwitcher)
                    .overlay(alignment: .topTrailing) {
                        if needsInput {
                            Circle()
                                .fill(PocketshellTheme.waiting)
                                .frame(width: 10, height: 10)
                                .accessibilityHidden(true)
                        }
                    }
                button(
                    "arrow.down.right.and.arrow.up.left", label: "Exit focus mode", id: "herdr-focus-exit",
                    action: onExit)
            }
            .padding(.top, insets.top >= 44 ? (insets.top - 44) / 2 : 6)
            .padding(.trailing, band == .vertical ? (insets.trailing - 44) / 2 : max(10, insets.trailing))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
    }

    private var needsInput: Bool {
        state.snapshot.map { !HerdrOutline($0).needingInput.isEmpty } ?? false
    }

    private func button(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(PocketshellTheme.ink)
                .frame(width: 44, height: 44)
                .background(PocketshellTheme.surface.opacity(0.92), in: Circle())
                .overlay(Circle().stroke(PocketshellTheme.border))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}
