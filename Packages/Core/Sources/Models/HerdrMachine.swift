import Foundation

public struct HerdrMachine: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var target: String
    public var session: String
    public var enabled: Bool

    public init(id: String, label: String, target: String, session: String = "default", enabled: Bool = true) {
        self.id = id
        self.label = label
        self.target = target
        self.session = session
        self.enabled = enabled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        target = try container.decode(String.self, forKey: .target)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? id
        session = try container.decodeIfPresent(String.self, forKey: .session) ?? "default"
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}
