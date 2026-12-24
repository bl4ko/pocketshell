import Foundation

extension HerdrOutline.Workspace {
    public var workingDirectory: String? {
        let panes = tabs.flatMap(\.panes)
        return panes.first(where: \.focused)?.cwd
            ?? tabs.first(where: \.focused)?.panes.first?.cwd
            ?? panes.lazy.compactMap(\.cwd).first
    }
}

extension HerdrOutline {
    public var workingDirectories: [String] {
        var seen = Set<String>()
        return panes.compactMap(\.cwd).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

public struct HerdrCreation: Sendable {
    public enum Result: Equatable, Sendable {
        case failed(String)
        case created(warning: String?)
    }

    public let item: HerdrNewItem
    public let label: String
    public let cwd: String?
    public let branch: String
    public let agentKind: String?

    public init(item: HerdrNewItem, label: String, cwd: String?, branch: String, agentKind: String?) {
        self.item = item
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.cwd = cwd
        self.branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        self.agentKind = agentKind
    }

    public var canCreate: Bool { !item.isWorktree || !branch.isEmpty }

    @MainActor
    public func run(
        session: HerdrServer, reserveAgentName: (String) -> String, exec: (String) async -> String?,
        onCreated: () async -> Void
    ) async -> Result {
        guard canCreate else { return .failed("Enter a branch name.") }
        let create = Herdr.createCommand(session: session, item: item, label: label, cwd: cwd, branch: branch)
        guard let output = await exec(create) else {
            return .failed("Could not confirm creation. Check the switcher before trying again.")
        }
        let paneID: String?
        switch Herdr.parseActionResult(output) {
        case .failed(_, let message): return .failed(message)
        case .done(let id): paneID = id
        }

        // Agent readiness can take 30 seconds. The pane is already usable, even at a trust prompt.
        await onCreated()
        let rename = item.isSplit && !label.isEmpty
        guard let paneID else {
            return .created(warning: rename || agentKind != nil ? "Herdr did not identify the new pane." : nil)
        }
        var warnings: [String] = []
        if rename {
            let command = Herdr.renameCommand(session: session, target: .pane(paneID), label: label)
            if case .failed(_, let message) = Herdr.parseActionResult(await exec(command) ?? "") {
                warnings.append("Could not name the pane. \(message)")
            }
        }
        if let agentKind {
            let name = reserveAgentName(agentKind)
            let command = Herdr.startAgentCommand(session: session, name: name, kind: agentKind, paneID: paneID)
            let result = Herdr.parseActionResult(await exec(command) ?? "")
            if !Herdr.agentStarted(result), case .failed(_, let message) = result {
                warnings.append("Check \(agentKind) in the new pane. \(message)")
            }
        }
        return .created(warning: warnings.isEmpty ? nil : warnings.joined(separator: "\n"))
    }
}
