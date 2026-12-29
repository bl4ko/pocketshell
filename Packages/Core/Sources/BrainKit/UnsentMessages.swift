import Combine
import Foundation
import MonitorKit

/// A message the user ordered that was still held when voice mode ended. Only a tap sends it.
public struct UnsentMessage: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let hostID: String
    public let agentID: String
    public let agentName: String
    let kind: String
    let cwd: String?
    public let text: String

    init(hostID: String, agent: BrainAgent, text: String) {
        id = UUID()
        self.hostID = hostID
        agentID = agent.id
        agentName = agent.spokenName
        kind = agent.kind.rawValue
        cwd = agent.cwd
        self.text = text
    }

    // tmux hands out pane ids again after a restart. The title and the folder can each change while an agent works.
    func isFor(_ agent: BrainAgent) -> Bool {
        agent.id == agentID && agent.kind.rawValue == kind
            && ((cwd != nil && agent.cwd == cwd) || agent.spokenName == agentName)
    }
}

@MainActor
public final class UnsentMessages: ObservableObject {
    @Published public private(set) var all: [UnsentMessage]
    private let file: URL

    public init(file: URL) {
        self.file = file
        all = (try? JSONDecoder().decode([UnsentMessage].self, from: Data(contentsOf: file))) ?? []
    }

    public func on(_ hostID: String) -> [UnsentMessage] { all.filter { $0.hostID == hostID } }

    public func remove(_ id: UUID) { update(all.filter { $0.id != id }) }

    func add(_ message: UnsentMessage) {
        let others = all.filter {
            ($0.hostID, $0.agentID, $0.text) != (message.hostID, message.agentID, message.text)
        }
        update(others + [message])
    }

    func delivered(_ text: String, to agent: BrainAgent, hostID: String) {
        update(all.filter { !($0.hostID == hostID && $0.isFor(agent) && $0.text == text) })
    }

    private func update(_ messages: [UnsentMessage]) {
        guard messages != all else { return }
        all = messages
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(messages) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

extension AgentToolbox {
    /// Returns why the message was not sent.
    public func send(_ message: UnsentMessage) async -> String? {
        guard let agents = await listAgents() else { return "The host is not connected." }
        guard agents.contains(where: message.isFor) else { return "Could not find \(message.agentName) where it was." }
        let action = AgentAction.sendPrompt(agentID: message.agentID, text: message.text)
        return Self.failure(await perform(PendingConfirmation(action: action, question: "")))
    }
}
