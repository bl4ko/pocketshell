import Foundation
import Models
import Testing

@Test func configExportRoundTripsThroughJSON() throws {
    let host = HostConfig(name: "mini", hostname: "192.0.2.10", port: 22, username: "alice", keyTag: "device")
    let workspace = WorkspaceConfig(
        savedTabs: [host.id.uuidString: [TabRecord(name: "agent", tmuxSession: "agents", windowIndex: 2)]],
        sessionOrder: [host.id.uuidString: ["agents"]]
    )
    let export = ConfigExport(
        hosts: [host],
        vncHosts: [],
        snippets: [],
        toolbarKeys: ToolbarKey.defaults,
        knownHosts: ["192.0.2.10:22": "SHA256:abc"],
        workspace: workspace
    )
    let data = try JSONEncoder().encode(export)
    let decoded = try JSONDecoder().decode(ConfigExport.self, from: data)
    #expect(decoded == export)
    #expect(decoded.version == 1)
}

@Test func hostWorkspaceRoundTripsThroughJSON() throws {
    let workspace = HostWorkspace(
        tabs: [TabRecord(name: "agent", tmuxSession: "agents", windowIndex: 2)],
        sessionOrder: ["agents", "infra"],
        updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    let data = try JSONEncoder().encode(workspace)
    let decoded = try JSONDecoder().decode(HostWorkspace.self, from: data)
    #expect(decoded == workspace)
}

@Test func herdrTabRecordRoundTripsThroughJSON() throws {
    let record = TabRecord(
        name: "agent",
        number: 1,
        tabGroup: "Herdr · work",
        herdrSession: "work",
        herdrWorkspaceID: "w1"
    )
    let data = try JSONEncoder().encode(record)
    #expect(try JSONDecoder().decode(TabRecord.self, from: data) == record)
    #expect(record.groupName == "Shells")
}

@Test func workspaceSyncWriteCommandEmbedsDecodablePayload() throws {
    let workspace = HostWorkspace(
        tabs: [TabRecord(tmuxSession: "agents", windowIndex: 0)],
        sessionOrder: ["agents"],
        updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    let command = try #require(WorkspaceSync.writeCommand(workspace))
    #expect(command.contains("mkdir -p \"$HOME/.config/pocketshell\""))
    #expect(command.contains("base64 -d > \"$HOME/.config/pocketshell/workspace.json."))
    #expect(command.contains(".tmp\" && mv "))
    let payload = try #require(command.components(separatedBy: "'").dropFirst(3).first)
    let data = try #require(Data(base64Encoded: payload))
    let decoded = try JSONDecoder().decode(HostWorkspace.self, from: data)
    #expect(decoded == workspace)
    #expect(WorkspaceSync.decode(String(decoding: data, as: UTF8.self)) == workspace)
}

@Test func workspaceSyncBacksUpReplacedState() throws {
    let old = HostWorkspace(updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
    let new = HostWorkspace(updatedAt: Date(timeIntervalSince1970: 1_800_000_100))
    let command = try #require(WorkspaceSync.writeCommand(new, replacing: old))
    #expect(command.contains("workspace.json.bak-1800000000000"))
    #expect(command.hasSuffix("\"$HOME/.config/pocketshell/workspace.json\""))
}

#if os(macOS)
    @Test func workspaceSyncDeltaReadReturnsSameWhenUnchanged() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ws-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func sh(_ cmd: String) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.environment = ["HOME": dir.path, "PATH": "/usr/bin:/bin"]
            process.arguments = ["-c", cmd]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            while process.isRunning { usleep(10_000) }
            return output
        }

        #expect(WorkspaceSync.parseDeltaRead(try sh(WorkspaceSync.deltaReadCommand(lastHash: nil))) == .missing)
        let ws = HostWorkspace(
            tabs: [TabRecord(tmuxSession: "dev", windowIndex: 0)],
            sessionOrder: ["dev"],
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        _ = try sh(try #require(WorkspaceSync.writeCommand(ws)))
        let first = WorkspaceSync.parseDeltaRead(try sh(WorkspaceSync.deltaReadCommand(lastHash: nil)))
        guard case .updated(let decoded, let hash) = first else {
            Issue.record("expected updated workspace")
            return
        }
        #expect(decoded == ws)
        #expect(hash != nil)
        #expect(WorkspaceSync.parseDeltaRead(try sh(WorkspaceSync.deltaReadCommand(lastHash: hash))) == .unchanged)

        var previous = ws
        for step in 1...7 {
            let next = HostWorkspace(
                tabs: [TabRecord(tmuxSession: "dev", windowIndex: step)],
                sessionOrder: ["dev"],
                updatedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(step * 10))
            )
            _ = try sh(try #require(WorkspaceSync.writeCommand(next, replacing: previous)))
            previous = next
        }
        let configDir = dir.appendingPathComponent(".config/pocketshell")
        let backups = try FileManager.default.contentsOfDirectory(atPath: configDir.path)
            .filter { $0.hasPrefix("workspace.json.bak-") }
        #expect(backups.count == 5)

        let existing = try Data(contentsOf: configDir.appendingPathComponent("workspace.json"))
        let failingWrite = try #require(WorkspaceSync.writeCommand(ws, replacing: previous))
            .replacingOccurrences(of: "base64 -d", with: "false")
        _ = try sh(failingWrite)
        #expect(try Data(contentsOf: configDir.appendingPathComponent("workspace.json")) == existing)
    }
#endif

@Test func workspaceSyncActionUsesLastWriterWins() {
    let old = Date(timeIntervalSince1970: 1_800_000_000)
    let new = Date(timeIntervalSince1970: 1_800_000_100)
    let remote = HostWorkspace(tabs: [], sessionOrder: [], updatedAt: new)

    #expect(WorkspaceSync.action(localUpdatedAt: nil, remote: nil) == .none)
    #expect(WorkspaceSync.action(localUpdatedAt: old, remote: nil) == .push)
    #expect(WorkspaceSync.action(localUpdatedAt: nil, remote: remote) == .apply(remote))
    #expect(WorkspaceSync.action(localUpdatedAt: old, remote: remote) == .apply(remote))
    #expect(WorkspaceSync.action(localUpdatedAt: new, remote: remote) == .none)
    #expect(
        WorkspaceSync.action(
            localUpdatedAt: new,
            remote: HostWorkspace(tabs: [], sessionOrder: [], updatedAt: old)
        ) == .push
    )
    #expect(WorkspaceSync.decode("") == nil)
    #expect(WorkspaceSync.decode("no session") == nil)
}

@Test func workspaceDerivesUniqueTmuxSessionsFromHostAndTabs() {
    let hostID = UUID()
    let workspace = WorkspaceConfig(
        savedTabs: [
            hostID.uuidString: [
                TabRecord(tmuxSession: "agents", windowIndex: 0),
                TabRecord(tmuxSession: "infra", windowIndex: 1),
                TabRecord(tmuxSession: "agents", windowIndex: 2),
            ]
        ]
    )

    #expect(workspace.tmuxSessions(hostID: hostID, configuredSession: "agents") == ["agents", "infra"])
}

@Test func workspaceMigrationUnionsTabsFromDifferentHosts() {
    let localHost = UUID()
    let remoteHost = UUID()
    let local = WorkspaceConfig(savedTabs: [localHost.uuidString: [TabRecord(tmuxSession: "agents")]])
    let remote = WorkspaceConfig(savedTabs: [remoteHost.uuidString: [TabRecord(tmuxSession: "infra")]])

    let merged = WorkspaceConfig.merged(local: local, remote: remote)
    #expect(merged.savedTabs[localHost.uuidString]?.first?.tmuxSession == "agents")
    #expect(merged.savedTabs[remoteHost.uuidString]?.first?.tmuxSession == "infra")
}

@Test func newerWorkspaceStateWinsIncludingTabClosure() {
    let hostID = UUID().uuidString
    let oldDate = Date(timeIntervalSince1970: 1)
    let newDate = Date(timeIntervalSince1970: 2)
    let local = WorkspaceConfig(
        savedTabs: [hostID: [TabRecord(tmuxSession: "agents")]],
        updatedAtByHost: [hostID: oldDate]
    )
    let remote = WorkspaceConfig(savedTabs: [hostID: []], updatedAtByHost: [hostID: newDate])

    #expect(WorkspaceConfig.merged(local: local, remote: remote).savedTabs[hostID] == [])
}

@Test func mergeByIDReplacesMatchingAndAppendsNew() {
    let a = HostConfig(name: "a", hostname: "1", port: 22, username: "u", keyTag: "k")
    let b = HostConfig(name: "b", hostname: "2", port: 22, username: "u", keyTag: "k")
    var aUpdated = a
    aUpdated.hostname = "1.new"
    let c = HostConfig(name: "c", hostname: "3", port: 22, username: "u", keyTag: "k")

    let merged = ConfigExport.mergeByID(existing: [a, b], incoming: [aUpdated, c])
    #expect(merged == [aUpdated, b, c])
}

@Test func herdrMachineTabRecordStaysApartFromTheLocalHerdrTab() throws {
    let machine = HerdrMachine(id: "m1a2b3", label: "macbook", target: "laptop.example")
    let local = TabRecord(number: 1, herdrSession: "default")
    let remote = TabRecord(number: 2, herdrSession: "default", herdrWorkspaceID: "w1", herdrMachine: machine)
    let data = try JSONEncoder().encode(remote)
    #expect(try JSONDecoder().decode(TabRecord.self, from: data) == remote)
    #expect(try JSONDecoder().decode(TabRecord.self, from: JSONEncoder().encode(local)).herdrMachine == nil)
    #expect(TabRecord.grouped([local, remote, remote]) == [local, remote])
    let named = TabRecord(name: "laptop", number: 2, herdrSession: "default", herdrMachine: machine)
    #expect(TabRecord.preservingNames(local: [named], remote: [local, remote]).map(\.name) == [nil, "laptop"])
}
