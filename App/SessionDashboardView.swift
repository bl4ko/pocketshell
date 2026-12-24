import HerdrKit
import Models
import MonitorKit
import SwiftUI
import TmuxKit

struct WindowDashboardItem: Identifiable {
    let window: TmuxWindow
    let preview: String
    let status: AgentStatus
    var id: Int { window.index }
}

extension ConnectionController {
    func loadDashboards(_ sessions: [TmuxSession], receive: (String, [WindowDashboardItem]) -> Void) async {
        await withTaskGroup(of: (String, [WindowDashboardItem]).self) { group in
            for session in sessions {
                group.addTask { (session.name, await self.dashboardItems(session: session.name)) }
            }
            for await (name, items) in group {
                guard !Task.isCancelled else { return }
                receive(name, items)
            }
        }
    }
}

struct WindowDashboardSheet: View {
    enum Target {
        case shell
        case herdr(HerdrSession)
        case tmux(String, TmuxWindow?)
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: AppStore
    @ObservedObject var connection: ConnectionController
    @State private var sessions: [TmuxSession] = []
    @State private var herdrSessions: [HerdrSession] = []
    @State private var windowsBySession: [String: [WindowDashboardItem]] = [:]
    @State private var recent: [RecentDirectory] = []
    @State private var creatingSession = false
    @State private var openingDirectory: RecentDirectory?
    @State private var directoryFailure: String?
    @State private var loading = true

    let host: HostConfig
    var onSelect: ((Target) -> Void)?

    var body: some View {
        NavigationStack {
            List {
                Section(host.name) {
                    Button {
                        select(.shell)
                    } label: {
                        Label("Plain shell", systemImage: "terminal")
                    }
                    .accessibilityIdentifier("session-plain-shell")
                    Button {
                        creatingSession = true
                    } label: {
                        Label("New tmux session", systemImage: "plus.rectangle.on.rectangle")
                    }
                    .accessibilityIdentifier("session-new-tmux")
                }
                .listRowBackground(PocketshellTheme.surface)
                if !herdrSessions.isEmpty {
                    Section("Herdr") {
                        ForEach(herdrSessions) { session in
                            Button {
                                select(.herdr(session))
                            } label: {
                                Label(
                                    session.isDefault ? "Default session" : session.name,
                                    systemImage: "square.stack.3d.up")
                            }
                            .accessibilityIdentifier("session-herdr-\(session.name)")
                        }
                    }
                    .listRowBackground(PocketshellTheme.surface)
                }
                if let session = host.tmuxSession, windowsBySession[session] == nil,
                    case .pickingSession(let windows, _) = connection.phase, !windows.isEmpty
                {
                    Section(session) {
                        ForEach(windows) { window in
                            Button {
                                select(.tmux(session, window))
                            } label: {
                                Text("\(window.index): \(window.shownName)")
                            }
                            .accessibilityIdentifier("session-window-\(session)-\(window.index)")
                        }
                    }
                    .listRowBackground(PocketshellTheme.surface)
                }
                if !recent.isEmpty {
                    Section("Recent directories") {
                        ForEach(recent) { directory in
                            Button {
                                open(directory)
                            } label: {
                                HStack {
                                    Image(systemName: "folder")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(directory.name)
                                            .font(PocketshellTheme.mono(13, weight: .semibold))
                                        Text(directory.path)
                                            .font(PocketshellTheme.mono(11))
                                            .foregroundStyle(PocketshellTheme.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.head)
                                    }
                                    Spacer()
                                    if openingDirectory == directory { ProgressView() }
                                }
                            }
                            .accessibilityIdentifier("session-directory-\(directory.path)")
                        }
                    }
                    .listRowBackground(PocketshellTheme.surface)
                }
                ForEach(sessions) { session in
                    Section(session.name) {
                        ForEach(windowsBySession[session.name] ?? []) { item in
                            Button {
                                select(.tmux(session.name, item.window))
                            } label: {
                                DashboardRow(item: item)
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(PocketshellTheme.surface)
                            .accessibilityIdentifier("session-window-\(session.name)-\(item.window.index)")
                        }
                    }
                }
                if loading {
                    ProgressView("Loading sessions…")
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
            }
            .disabled(openingDirectory != nil)
            .navigationTitle("New Tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if onSelect != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(openingDirectory != nil)
                            .accessibilityIdentifier("new-tab-cancel")
                    }
                }
            }
            .sheet(isPresented: $creatingSession) {
                TmuxCreateSheet(controller: connection, hostName: host.name, sessions: sessions) { name in
                    creatingSession = false
                    select(.tmux(name, nil))
                }
            }
            .alert(
                "Could not open folder",
                isPresented: Binding(
                    get: { directoryFailure != nil }, set: { if !$0 { directoryFailure = nil } }
                )
            ) {
                Button("OK") {}
            } message: {
                Text(directoryFailure ?? "")
            }
            .themedScreen()
            .task {
                await refresh()
            }
            .refreshable {
                await refresh(force: true)
            }
        }
        .interactiveDismissDisabled(openingDirectory != nil)
        .presentationDragIndicator(.visible)
    }

    private func select(_ target: Target) {
        if let onSelect {
            onSelect(target)
            return
        }
        Task {
            guard case .pickingSession = connection.phase else { return }
            switch target {
            case .shell: await connection.openPlainShell()
            case .herdr(let session): await connection.selectHerdrSession(session)
            case .tmux(let session, let window):
                await connection.jump(toSession: session, windowIndex: window?.index, windowID: window?.windowID)
            }
        }
    }

    private func open(_ directory: RecentDirectory) {
        guard openingDirectory == nil else { return }
        openingDirectory = directory
        Task {
            defer { openingDirectory = nil }
            do {
                let target = try await connection.createInDirectory(directory.path)
                select(.tmux(target.session, target.window))
            } catch {
                directoryFailure = "Check \(directory.path) and the tmux session before trying again."
            }
        }
    }

    private func refresh(force: Bool = false) async {
        async let herdr: Void = loadHerdr(force: force)
        async let folders: Void = loadRecentDirectories()
        var list = await connection.tmuxSessions()
        guard !Task.isCancelled else { return }
        if let saved = store.sessionOrder[host.id.uuidString] {
            list = Tmux.orderSessions(list, by: saved)
        }
        sessions = list
        await connection.loadDashboards(list) { windowsBySession[$0] = $1 }
        _ = await (folders, herdr)
        loading = false
    }

    private func loadHerdr(force: Bool) async {
        if !force, case .pickingSession(_, let initial) = connection.phase {
            herdrSessions = initial
        } else {
            let sessions = await connection.herdrSessions(refresh: force)
            if !Task.isCancelled { herdrSessions = sessions }
        }
    }

    private func loadRecentDirectories() async {
        let directories = await connection.recentDirectories()
        if !Task.isCancelled { recent = directories }
    }
}

struct DashboardRow: View {
    let item: WindowDashboardItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(item.status.chromeColor)
                    .frame(width: 8, height: 8)
                Text("\(item.window.index): \(item.window.shownName)")
                    .font(PocketshellTheme.mono(14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(item.status.label)
                    .font(PocketshellTheme.mono(11, weight: .semibold))
                    .foregroundStyle(item.status.chromeTextColor)
                    .fixedSize(horizontal: true, vertical: false)
                if item.window.active {
                    Image(systemName: "eye")
                        .font(.caption)
                        .foregroundStyle(PocketshellTheme.secondary)
                        .accessibilityLabel("Active window")
                }
            }
            if !item.preview.isEmpty {
                Text(item.preview)
                    .font(PocketshellTheme.mono(11))
                    .foregroundStyle(PocketshellTheme.body)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}
