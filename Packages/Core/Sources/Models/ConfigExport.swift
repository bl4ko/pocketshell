import Foundation

public struct TabRecord: Codable, Equatable, Sendable {
    public var name: String?
    public var tmuxSession: String?
    public var windowIndex: Int?
    public var number: Int?
    public var windowName: String?
    public var windowID: String?
    public var tabGroup: String?
    public var herdrSession: String?
    public var herdrWorkspaceID: String?
    public var herdrMachine: HerdrMachine?

    public init(
        name: String? = nil,
        tmuxSession: String? = nil,
        windowIndex: Int? = nil,
        number: Int? = nil,
        windowName: String? = nil,
        windowID: String? = nil,
        tabGroup: String? = nil,
        herdrSession: String? = nil,
        herdrWorkspaceID: String? = nil,
        herdrMachine: HerdrMachine? = nil
    ) {
        self.name = name
        self.tmuxSession = tmuxSession
        self.windowIndex = windowIndex
        self.number = number
        self.windowName = windowName
        self.windowID = windowID
        self.tabGroup = tabGroup
        self.herdrSession = herdrSession
        self.herdrWorkspaceID = herdrWorkspaceID
        self.herdrMachine = herdrMachine
    }

    public var groupName: String {
        herdrSession == nil ? tabGroup ?? tmuxSession ?? "Shells" : "Shells"
    }

    public static let noPreview = "No preview yet"

    public var previewPlaceholder: String { "\(Self.noPreview)\n\(attachmentDescription)" }

    public var attachmentDescription: String {
        if let tmuxSession {
            return "tmux session \(tmuxSession), \(windowIndex.map { "window \($0)" } ?? "current window")"
        }
        if let herdrMachine { return "Herdr machine \(herdrMachine.label)" }
        if let herdrSession { return "Herdr session \(herdrSession)" }
        return "plain shell"
    }

    public var attachmentLabel: String {
        if let tmuxSession { return "⌗ \(tmuxSession) › \(windowIndex.map(String.init) ?? "current")" }
        if let herdr = herdrMachine?.label ?? herdrSession { return "Herdr › \(herdr)" }
        return "plain shell · no tmux"
    }

    public func sameHerdrServer(as other: TabRecord) -> Bool {
        herdrSession != nil && herdrSession == other.herdrSession && herdrMachine?.id == other.herdrMachine?.id
    }

    public func matchesWindow(of other: TabRecord) -> Bool {
        guard tmuxSession == other.tmuxSession else { return false }
        if let id = windowID, let otherID = other.windowID { return id == otherID }
        return windowIndex == other.windowIndex
    }

    public static func preservingNames(local: [TabRecord], remote: [TabRecord]) -> [TabRecord] {
        remote.map { record in
            let match = local.first {
                if record.tmuxSession != nil { return $0.matchesWindow(of: record) }
                if record.herdrSession != nil { return $0.sameHerdrServer(as: record) }
                return $0.tmuxSession == nil && $0.number == record.number
            }
            guard let match else { return record }
            var merged = record
            if merged.name == nil { merged.name = match.name }
            if merged.windowName == nil { merged.windowName = match.windowName }
            if merged.tabGroup == nil { merged.tabGroup = match.tabGroup }
            return merged
        }
    }

    public static func grouped(_ records: [TabRecord]) -> [TabRecord] {
        var unique: [TabRecord] = []
        for record in records {
            if record.tmuxSession != nil, record.windowID != nil || record.windowIndex != nil,
                unique.contains(where: { $0.matchesWindow(of: record) })
            {
                continue
            }
            if record.herdrSession != nil, unique.contains(where: { $0.sameHerdrServer(as: record) }) {
                continue
            }
            unique.append(record)
        }
        var order: [String] = []
        var groups: [String: [TabRecord]] = [:]
        for record in unique {
            if groups[record.groupName] == nil { order.append(record.groupName) }
            groups[record.groupName, default: []].append(record)
        }
        return order.flatMap { groups[$0] ?? [] }
    }
}

public struct HostWorkspace: Codable, Equatable, Sendable {
    public var tabs: [TabRecord]
    public var sessionOrder: [String]
    public var updatedAt: Date

    public init(tabs: [TabRecord] = [], sessionOrder: [String] = [], updatedAt: Date) {
        self.tabs = tabs
        self.sessionOrder = sessionOrder
        self.updatedAt = updatedAt
    }
}

public struct WorkspaceConfig: Codable, Equatable, Sendable {
    public var savedTabs: [String: [TabRecord]]
    public var sessionOrder: [String: [String]]
    public var updatedAtByHost: [String: Date]?

    public init(
        savedTabs: [String: [TabRecord]] = [:],
        sessionOrder: [String: [String]] = [:],
        updatedAtByHost: [String: Date]? = nil
    ) {
        self.savedTabs = savedTabs
        self.sessionOrder = sessionOrder
        self.updatedAtByHost = updatedAtByHost
    }

    public func tmuxSessions(hostID: UUID, configuredSession: String?) -> [String] {
        var sessions = configuredSession.map { [$0] } ?? []
        for session in savedTabs[hostID.uuidString]?.compactMap(\.tmuxSession) ?? [] where !sessions.contains(session) {
            sessions.append(session)
        }
        return sessions
    }

    public static func merged(local: Self, remote: Self) -> Self {
        let localDates = local.updatedAtByHost ?? [:]
        let remoteDates = remote.updatedAtByHost ?? [:]
        let hostIDs = Set(local.savedTabs.keys)
            .union(remote.savedTabs.keys)
            .union(local.sessionOrder.keys)
            .union(remote.sessionOrder.keys)
            .union(localDates.keys)
            .union(remoteDates.keys)
        var tabs = local.savedTabs
        var order = local.sessionOrder
        var dates = localDates

        for hostID in hostIDs {
            switch (localDates[hostID], remoteDates[hostID]) {
            case let (localDate?, remoteDate?):
                if remoteDate >= localDate {
                    tabs[hostID] = remote.savedTabs[hostID]
                    order[hostID] = remote.sessionOrder[hostID]
                    dates[hostID] = remoteDate
                }
            case (nil, _?):
                tabs[hostID] = remote.savedTabs[hostID]
                order[hostID] = remote.sessionOrder[hostID]
                dates[hostID] = remoteDates[hostID]
            case (_?, nil):
                break
            case (nil, nil):
                if let remoteTabs = remote.savedTabs[hostID] {
                    var records = tabs[hostID] ?? []
                    records.append(contentsOf: remoteTabs.filter { !records.contains($0) })
                    tabs[hostID] = records
                }
                if order[hostID] == nil {
                    order[hostID] = remote.sessionOrder[hostID]
                }
            }
        }
        return Self(savedTabs: tabs, sessionOrder: order, updatedAtByHost: dates)
    }
}

public struct ConfigExport: Codable, Equatable, Sendable {
    public var version: Int
    public var hosts: [HostConfig]
    public var vncHosts: [VNCHostConfig]
    public var snippets: [Snippet]
    public var toolbarKeys: [ToolbarKey]
    public var knownHosts: [String: String]
    public var workspace: WorkspaceConfig?
    public var voice: SyncedFields?

    public init(
        hosts: [HostConfig],
        vncHosts: [VNCHostConfig],
        snippets: [Snippet],
        toolbarKeys: [ToolbarKey],
        knownHosts: [String: String],
        workspace: WorkspaceConfig? = nil,
        voice: SyncedFields? = nil
    ) {
        version = 1
        self.hosts = hosts
        self.vncHosts = vncHosts
        self.snippets = snippets
        self.toolbarKeys = toolbarKeys
        self.knownHosts = knownHosts
        self.workspace = workspace
        self.voice = voice
    }

    public static func mergeByID<T: Identifiable & Equatable>(existing: [T], incoming: [T]) -> [T] {
        var result = existing
        for item in incoming {
            if let index = result.firstIndex(where: { $0.id == item.id }) {
                result[index] = item
            } else {
                result.append(item)
            }
        }
        return result
    }

    public func importSummary(existingHosts: [HostConfig], voiceBaseURLKey: String) -> ConfigImportSummary {
        let existingIDs = Set(existingHosts.map(\.id))
        let newHosts = hosts.filter { !existingIDs.contains($0.id) }
        let overwrittenHosts = hosts.filter { existingIDs.contains($0.id) }
        let hostsWithOnConnect = hosts.filter {
            !($0.onConnectCommand?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        let voiceBaseURL = voice?.fields[voiceBaseURLKey]?.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasVoiceSettings = voice?.fields.values.contains(where: { !$0.value.isEmpty }) ?? false
        return ConfigImportSummary(
            newHosts: newHosts,
            overwrittenHosts: overwrittenHosts,
            hostsWithOnConnect: hostsWithOnConnect,
            vncHostCount: vncHosts.count,
            snippetCount: snippets.count,
            toolbarKeyCount: toolbarKeys.count,
            knownHostsCount: knownHosts.count,
            voiceBaseURL: voiceBaseURL?.isEmpty == false ? voiceBaseURL : nil,
            hasVoiceSettings: hasVoiceSettings
        )
    }

    public func sanitized(existingHosts: [HostConfig], options: ConfigImportOptions) -> ConfigExport {
        let existingIDs = Set(existingHosts.map(\.id))
        let filteredHosts: [HostConfig]
        if options.includeHosts {
            filteredHosts = hosts.compactMap { host in
                if !options.allowHostOverwrites, existingIDs.contains(host.id) { return nil }
                var copy = host
                if !options.allowOnConnectCommands { copy.onConnectCommand = nil }
                return copy
            }
        } else {
            filteredHosts = []
        }
        return ConfigExport(
            hosts: filteredHosts,
            vncHosts: options.includeVNCHosts ? vncHosts : [],
            snippets: options.includeSnippets ? snippets : [],
            toolbarKeys: options.includeToolbarKeys ? toolbarKeys : [],
            knownHosts: options.includeKnownHosts ? knownHosts : [:],
            workspace: nil,
            voice: options.includeVoice ? voice : nil
        )
    }
}

public struct ConfigImportOptions: Equatable, Sendable {
    public var includeHosts: Bool
    public var allowHostOverwrites: Bool
    public var allowOnConnectCommands: Bool
    public var includeVNCHosts: Bool
    public var includeSnippets: Bool
    public var includeToolbarKeys: Bool
    public var includeKnownHosts: Bool
    public var includeVoice: Bool

    public init(
        includeHosts: Bool = true,
        allowHostOverwrites: Bool = false,
        allowOnConnectCommands: Bool = false,
        includeVNCHosts: Bool = true,
        includeSnippets: Bool = true,
        includeToolbarKeys: Bool = true,
        includeKnownHosts: Bool = false,
        includeVoice: Bool = false
    ) {
        self.includeHosts = includeHosts
        self.allowHostOverwrites = allowHostOverwrites
        self.allowOnConnectCommands = allowOnConnectCommands
        self.includeVNCHosts = includeVNCHosts
        self.includeSnippets = includeSnippets
        self.includeToolbarKeys = includeToolbarKeys
        self.includeKnownHosts = includeKnownHosts
        self.includeVoice = includeVoice
    }

    public static let safeDefault = ConfigImportOptions()
}

public struct ConfigImportSummary: Equatable, Sendable {
    public let newHosts: [HostConfig]
    public let overwrittenHosts: [HostConfig]
    public let hostsWithOnConnect: [HostConfig]
    public let vncHostCount: Int
    public let snippetCount: Int
    public let toolbarKeyCount: Int
    public let knownHostsCount: Int
    public let voiceBaseURL: String?
    public let hasVoiceSettings: Bool
}
