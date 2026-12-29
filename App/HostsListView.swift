import BrainKit
import KeyKit
import Models
import SwiftUI

struct HostsListView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var monitor: SessionMonitor
    @AppStorage(AppSettings.terminalThemeKey) private var themeName = TerminalTheme.defaultTheme.name
    @ObservedObject private var router = NotificationRouter.shared
    @ObservedObject private var unsent = BrainSettings.unsentMessages
    @State private var path = NavigationPath()
    @State private var editingHost: HostConfig?
    @State private var addingHost = false
    @State private var addingVNCHost = false
    @State private var editingVNCHost: VNCHostConfig?
    @State private var runningSnippet: SnippetRun?
    @State private var hostChoice: HostConfig?
    @State private var largeTextHostChoice: HostConfig?
    @State private var chosenPath: NavigationPath?

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    header
                    if let snapshot = monitor.snapshot, !snapshot.windows.isEmpty {
                        agentSummary(snapshot.windows)
                    }
                    ForEach(groupedHosts, id: \.0) { group, hosts in
                        VStack(alignment: .leading, spacing: 8) {
                            if let group {
                                sectionLabel(group)
                            }
                            ForEach(hosts) { host in
                                hostRow(host)
                            }
                        }
                    }
                    if !store.vncHosts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionLabel("Desktops")
                            ForEach(store.vncHosts) { host in
                                vncHostRow(host)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .id(themeName)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: HostConfig.self) { host in
                HostTabsScreen(host: host) { newHost in
                    path.removeLast()
                    path.append(newHost)
                }
            }
            .navigationDestination(for: HerdrHostDestination.self) { destination in
                HostTabsScreen(host: destination.host, herdrDestination: destination) { newHost in
                    path.removeLast()
                    path.append(newHost)
                }
            }
            .navigationDestination(for: VNCHostConfig.self) { host in
                VNCDesktopScreen(host: host)
            }
            .sheet(isPresented: $addingHost) { HostFormView(host: nil) }
            .sheet(item: $editingHost) { host in HostFormView(host: host) }
            .sheet(isPresented: $addingVNCHost) { VNCHostFormView(host: nil) }
            .sheet(item: $editingVNCHost) { host in VNCHostFormView(host: host) }
            .sheet(item: $runningSnippet) { run in
                SnippetRunView(host: run.host, snippet: run.snippet)
            }
            .sheet(item: $largeTextHostChoice, onDismiss: openChosenPath) { host in
                HostChoiceSheet(
                    name: host.name,
                    textSize: DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .accessibility5,
                    openHerdr: { chosenPath = NavigationPath([HerdrHostDestination(host: host)]) },
                    openShells: { chosenPath = NavigationPath([host]) }
                )
            }
            .overlay {
                if store.hosts.isEmpty, store.vncHosts.isEmpty {
                    ContentUnavailableView(
                        "No hosts",
                        systemImage: "server.rack",
                        description: Text("Add a host, then install the device key from the Keys screen.")
                    )
                }
            }
            .confirmationDialog(
                "Open \(hostChoice?.name ?? "host")",
                isPresented: Binding(
                    get: { hostChoice != nil },
                    set: { if !$0 { hostChoice = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let host = hostChoice {
                    Button("Herdr") { path.append(HerdrHostDestination(host: host)) }
                    Button("Shells & tmux") { path.append(host) }
                    Button("Cancel", role: .cancel) {}
                }
            } message: {
                Text("Use Herdr workspaces or open your PocketShell tabs.")
            }
            .paperScreen()
        }
        .onChange(of: router.pending) { _, target in
            openPendingTarget(target)
        }
        .onChange(of: router.hostsListRequest) { _, _ in
            clearHostChoice()
            path = NavigationPath()
        }
        .onAppear {
            if ProcessInfo.processInfo.environment["PS_UI_TEST"] == "1",
                let fixture = ProcessInfo.processInfo.environment["PS_UI_TEST_NOTIFICATION_TARGET"],
                let target = try? JSONDecoder().decode(SessionTarget.self, from: Data(fixture.utf8))
            {
                router.pending = target
            }
            openPendingTarget(router.pending)
        }
    }

    private func openPendingTarget(_ target: SessionTarget?) {
        guard let target, let host = store.hosts.first(where: { $0.id == target.hostID }) else { return }
        clearHostChoice()
        path = NavigationPath()
        if target.backend == "herdr", let session = target.session {
            path.append(HerdrHostDestination(host: host, session: session, workspaceID: target.workspaceID))
        } else {
            path.append(host)
        }
    }

    private func clearHostChoice() {
        hostChoice = nil
        largeTextHostChoice = nil
        chosenPath = nil
    }

    private func openChosenPath() {
        guard let chosenPath else { return }
        path = chosenPath
        self.chosenPath = nil
    }

    private var header: some View {
        HStack(spacing: 10) {
            brand
            Spacer(minLength: 4)
            NavigationLink {
                KeysView()
            } label: {
                headerButton("key")
            }
            .accessibilityLabel("Keys")
            NavigationLink {
                SettingsView()
            } label: {
                headerButton("gearshape")
            }
            .accessibilityLabel("Settings")
            Menu {
                Button("SSH Host") { addingHost = true }
                Button("VNC Desktop") { addingVNCHost = true }
                Divider()
                NavigationLink {
                    SnippetsView()
                } label: {
                    Label("Snippets", systemImage: "text.badge.plus")
                }
            } label: {
                headerButton("plus", accent: true)
            }
            .accessibilityIdentifier("plus")
        }
    }

    private var brand: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(PocketshellTheme.accent)
                    .shadow(color: PocketshellTheme.accent.opacity(0.27), radius: 3, y: 2)
                HStack(spacing: 2) {
                    Text("❯")
                        .font(PocketshellTheme.mono(17, weight: .bold))
                    Rectangle().frame(width: 5, height: 2)
                }
                .foregroundStyle(.white)
            }
            .frame(width: 30, height: 30)
            .accessibilityHidden(true)
            (Text("pocket").foregroundStyle(PocketshellTheme.ink)
                + Text("shell").foregroundStyle(PocketshellTheme.accent))
                .font(PocketshellTheme.mono(21, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .accessibilityLabel("PocketShell")
                .accessibilityIdentifier("wordmark")
        }
    }

    private func headerButton(_ icon: String, accent: Bool = false) -> some View {
        Image(systemName: icon)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(accent ? .white : PocketshellTheme.secondary)
            .frame(width: 38, height: 38)
            .background(accent ? PocketshellTheme.accent : PocketshellTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                if !accent {
                    RoundedRectangle(cornerRadius: 10).stroke(PocketshellTheme.border)
                }
            }
            .shadow(color: accent ? PocketshellTheme.accent.opacity(0.27) : .clear, radius: 3, y: 2)
    }

    private func agentSummary(_ windows: [SessionSnapshot.Window]) -> some View {
        HStack(spacing: 14) {
            Text("AGENTS")
                .font(PocketshellTheme.mono(9, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(PocketshellTheme.muted)
            Spacer()
            summaryItem(windows, status: "busy", color: PocketshellTheme.busy)
            summaryItem(windows, status: "needs input", color: PocketshellTheme.accent, glow: true)
            summaryItem(windows, status: "done", color: PocketshellTheme.idle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(PocketshellTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(PocketshellTheme.border))
    }

    private func summaryItem(_ windows: [SessionSnapshot.Window], status: String, color: Color, glow: Bool = false)
        -> some View
    {
        let count = windows.count {
            status == "done" ? $0.status == "done" || $0.status == "idle" : $0.status == status
        }
        return HStack(spacing: 4) {
            statusDot(color, glow: glow)
            Text("\(count) \(status)")
                .font(PocketshellTheme.mono(9, weight: .semibold))
                .foregroundStyle(PocketshellTheme.secondary)
        }
    }

    private var groupedHosts: [(String?, [HostConfig])] {
        let grouped = Dictionary(grouping: store.hosts) { $0.group }
        var result: [(String?, [HostConfig])] = []
        if let ungrouped = grouped[nil] { result.append((nil, ungrouped)) }
        for group in grouped.keys.compactMap({ $0 }).sorted() {
            result.append((group, grouped[group] ?? []))
        }
        return result
    }

    private func sectionLabel(_ label: String) -> some View {
        Text(label.uppercased())
            .font(PocketshellTheme.mono(10, weight: .semibold))
            .tracking(1.6)
            .foregroundStyle(PocketshellTheme.muted)
            .padding(.top, 2)
    }

    private func hostRow(_ host: HostConfig) -> some View {
        let windows = monitor.snapshot?.windows.filter { $0.host == host.name } ?? []
        let herdrWindows = windows.filter { $0.backend == "herdr" }
        let records = store.savedTabs[host.id.uuidString] ?? []
        let displayRecords = records.filter { record in
            guard let session = record.herdrSession else { return true }
            return !herdrWindows.contains { $0.session == session }
        }
        let matchedWindows = displayRecords.compactMap { record in
            windows.first {
                $0.backend != "herdr" && $0.session == record.tmuxSession && $0.index == record.windowIndex
            }
        }
        let needsInput = (matchedWindows + herdrWindows).contains { $0.status == "needs input" }
        return Button {
            if monitor.herdrSessions.cached(for: host)?.isEmpty == true {
                path.append(host)
            } else if UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory {
                largeTextHostChoice = host
            } else {
                hostChoice = host
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.name)
                            .font(PocketshellTheme.mono(16, weight: .bold))
                            .foregroundStyle(PocketshellTheme.ink)
                        Text("\(host.username)@\(host.hostname):\(String(host.port))")
                            .font(PocketshellTheme.mono(11))
                            .foregroundStyle(PocketshellTheme.muted)
                        if let count = host.alternateHostnames?.count, count > 0 {
                            Text("+\(count) alternate \(count == 1 ? "address" : "addresses")")
                                .font(PocketshellTheme.mono(9))
                                .foregroundStyle(PocketshellTheme.faint)
                        }
                    }
                    Spacer()
                    if !records.isEmpty {
                        Text(CountLabel.openTabs(records.count).uppercased())
                            .accessibilityLabel(CountLabel.openTabs(records.count))
                            .font(PocketshellTheme.mono(10, weight: .bold))
                            .foregroundStyle(PocketshellTheme.accentDark)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(PocketshellTheme.accentTint)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(PocketshellTheme.accentBorder))
                    }
                }
                let unsentCount = unsent.on(host.id.uuidString).count
                if unsentCount > 0 {
                    Label(
                        unsentCount == 1 ? "1 voice message not sent" : "\(unsentCount) voice messages not sent",
                        systemImage: "exclamationmark.bubble"
                    )
                    .font(PocketshellTheme.mono(12, weight: .semibold))
                    .foregroundStyle(PocketshellTheme.accentDark)
                }
                let attention =
                    attentionRows(host: host, records: displayRecords, windows: windows)
                    + herdrWindows.filter { $0.status != "idle" || herdrUnseen(host: host, window: $0) }
                    .map {
                        AttentionRow(label: $0.name, status: $0.status, unseen: herdrUnseen(host: host, window: $0))
                    }
                if displayRecords.isEmpty, herdrWindows.isEmpty {
                    HStack {
                        let sessions = store.tmuxSessions(for: host)
                        Text(
                            sessions.isEmpty
                                ? "… · no tmux" : "\(sessions.joined(separator: ", ")) · waiting for status")
                        Spacer()
                        Text("—")
                    }
                    .font(PocketshellTheme.mono(10))
                    .foregroundStyle(PocketshellTheme.faint)
                } else {
                    statusSummary(records: displayRecords, windows: windows, herdr: herdrWindows)
                    ForEach(attention.prefix(4)) { row in
                        attentionRow(row)
                    }
                }
            }
            .padding(14)
            .background(needsInput ? PocketshellTheme.accentTint : PocketshellTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(needsInput ? PocketshellTheme.accentBorder : PocketshellTheme.border)
            }
            .shadow(color: PocketshellTheme.ink.opacity(0.06), radius: 1, y: 1)
            .shadow(color: needsInput ? PocketshellTheme.accent.opacity(0.08) : .clear, radius: 0, x: 0, y: 0)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Edit") { editingHost = host }
            let snippets = execSnippets(for: host)
            if !snippets.isEmpty {
                Section {
                    if snippets.count > 3 {
                        Menu("Run Snippet", systemImage: "play") { runButtons(snippets, on: host) }
                    } else {
                        runButtons(snippets, on: host)
                    }
                }
            }
            Section {
                Button("Delete", role: .destructive) { store.hosts.removeAll { $0.id == host.id } }
            }
        }
    }

    private func runButtons(_ snippets: [Snippet], on host: HostConfig) -> some View {
        ForEach(snippets) { snippet in
            Button("Run " + snippet.name, systemImage: "play") {
                runningSnippet = SnippetRun(host: host, snippet: snippet)
            }
        }
    }

    private func herdrUnseen(host: HostConfig, window: SessionSnapshot.Window) -> Bool {
        window.paneID.map {
            monitor.unseenFinished.contains(
                SessionMonitor.herdrAgentKey(hostID: host.id, session: window.session, paneID: $0))
        } ?? false
    }

    private func attentionRows(host: HostConfig, records: [TabRecord], windows: [SessionSnapshot.Window])
        -> [AttentionRow]
    {
        records.enumerated().compactMap { index, record in
            let window = windows.first { $0.session == record.tmuxSession && $0.index == record.windowIndex }
            let unseen = unseenTab(host: host, record: record, window: window)
            guard let status = window?.status, status != "idle" || unseen else { return nil }
            return AttentionRow(
                label: record.name ?? window.map(windowName) ?? "tab \(index + 1)",
                status: status,
                unseen: unseen
            )
        }
    }

    private func statusSummary(
        records: [TabRecord],
        windows: [SessionSnapshot.Window],
        herdr: [SessionSnapshot.Window]
    ) -> some View {
        let matched =
            records.compactMap { record in
                windows.first { $0.session == record.tmuxSession && $0.index == record.windowIndex }
            } + herdr
        let counts = Dictionary(grouping: matched, by: \.status).mapValues(\.count)
        return HStack(spacing: 10) {
            ForEach(["busy", "needs input", "idle"], id: \.self) { status in
                if let count = counts[status], count > 0 {
                    HStack(spacing: 4) {
                        statusDot(statusColor(status), glow: status == "needs input")
                        Text("\(count) \(status)")
                            .font(PocketshellTheme.mono(10))
                            .foregroundStyle(statusTextColor(status))
                    }
                }
            }
            Spacer()
            if let updatedAt = monitor.snapshot?.updatedAt, !matched.isEmpty {
                Text(age(updatedAt))
                    .font(PocketshellTheme.mono(10))
                    .foregroundStyle(PocketshellTheme.faint)
            }
        }
    }

    private func attentionRow(_ row: AttentionRow) -> some View {
        HStack(spacing: 6) {
            statusDot(row.unseen ? .blue : statusColor(row.status), glow: row.unseen || row.status == "needs input")
            Text(row.label)
                .font(PocketshellTheme.mono(12, weight: .semibold))
                .foregroundStyle(PocketshellTheme.body)
                .lineLimit(1)
            Text(row.unseen ? "done" : row.status)
                .font(PocketshellTheme.mono(10))
                .foregroundStyle(statusTextColor(row.status))
            Spacer()
        }
    }

    private func unseenTab(host: HostConfig, record: TabRecord, window: SessionSnapshot.Window?) -> Bool {
        guard window?.status == "idle", let session = record.tmuxSession, let index = record.windowIndex else {
            return false
        }
        return monitor.unseenFinished.contains(
            SessionMonitor.windowKey(hostID: host.id, session: session, windowIndex: index))
    }

    private func windowName(_ window: SessionSnapshot.Window) -> String {
        window.name.split(separator: ":", maxSplits: 1).last.map {
            String($0).trimmingCharacters(in: .whitespaces)
        } ?? window.name
    }

    private func vncHostRow(_ host: VNCHostConfig) -> some View {
        NavigationLink(value: host) {
            HStack(spacing: 12) {
                Image(systemName: "display")
                    .foregroundStyle(PocketshellTheme.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name)
                        .font(PocketshellTheme.mono(14, weight: .bold))
                        .foregroundStyle(PocketshellTheme.ink)
                    Text("vnc://\(host.hostname):\(String(host.port))")
                        .font(PocketshellTheme.mono(11))
                        .foregroundStyle(PocketshellTheme.muted)
                }
                Spacer()
            }
            .padding(14)
            .background(PocketshellTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(PocketshellTheme.border))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Edit") { editingVNCHost = host }
            Button("Delete", role: .destructive) { store.deleteVNCHost(host) }
        }
    }

    private func statusDot(_ color: Color, glow: Bool = false) -> some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .shadow(color: glow ? color.opacity(0.4) : .clear, radius: 4)
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "busy": PocketshellTheme.busy
        case "needs input": PocketshellTheme.waiting
        default: PocketshellTheme.idle
        }
    }

    private func statusTextColor(_ status: String) -> Color {
        switch status {
        case "busy": PocketshellTheme.busyText
        case "needs input": PocketshellTheme.waitingText
        default: PocketshellTheme.idleText
        }
    }

    private func age(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3_600 { return "\(seconds / 60)m" }
        return "\(seconds / 3_600)h"
    }

    private func execSnippets(for host: HostConfig) -> [Snippet] {
        store.snippets.filter {
            $0.runMode == .execAndShowOutput && ($0.hostID == nil || $0.hostID == host.id)
        }
    }
}

struct AttentionRow: Identifiable {
    let label: String
    let status: String
    let unseen: Bool
    var id: String { "\(label)|\(status)|\(unseen)" }
}

struct SnippetRun: Identifiable {
    let host: HostConfig
    let snippet: Snippet
    var id: UUID { snippet.id }
}

struct HerdrHostDestination: Hashable {
    let host: HostConfig
    var session: String?
    var workspaceID: String?
}
