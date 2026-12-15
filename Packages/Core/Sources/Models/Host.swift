import Foundation

public struct HostConfig: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var hostname: String
    public var port: Int
    public var username: String
    public var keyTag: String
    public var tmuxSession: String?
    public var onConnectCommand: String?
    public var group: String?
    public var proxyJump: UUID?
    public var alternateHostnames: [String]?

    public init(
        id: UUID = UUID(),
        name: String,
        hostname: String,
        port: Int = 22,
        username: String,
        keyTag: String,
        tmuxSession: String? = nil,
        onConnectCommand: String? = nil,
        group: String? = nil,
        proxyJump: UUID? = nil,
        alternateHostnames: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.keyTag = keyTag
        self.tmuxSession = tmuxSession
        self.onConnectCommand = onConnectCommand
        self.group = group
        self.proxyJump = proxyJump
        self.alternateHostnames = alternateHostnames
    }

    public var hostnames: [String] {
        var result: [String] = []
        for value in [hostname] + (alternateHostnames ?? []) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, !result.contains(value) { result.append(value) }
        }
        return result
    }
}

public enum JumpChainError: Error, Equatable, LocalizedError {
    case missingBastion(UUID)
    case cyclicProxyJump(UUID)

    public var errorDescription: String? {
        switch self {
        case .missingBastion: "ProxyJump bastion host is missing."
        case .cyclicProxyJump: "ProxyJump configuration contains a cycle."
        }
    }
}

extension HostConfig {
    public static func jumpChain(to host: HostConfig, in hosts: [HostConfig]) throws -> [HostConfig] {
        var chain: [HostConfig] = []
        var visited: Set<UUID> = [host.id]
        var current = host
        while let next = current.proxyJump {
            if visited.contains(next) { throw JumpChainError.cyclicProxyJump(next) }
            guard let bastion = hosts.first(where: { $0.id == next }) else {
                throw JumpChainError.missingBastion(next)
            }
            visited.insert(next)
            chain.append(bastion)
            current = bastion
        }
        return chain.reversed()
    }
}
