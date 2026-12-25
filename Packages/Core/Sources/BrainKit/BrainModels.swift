import Foundation

public enum BrainModelList {
    static let excluded = ["image", "embedding", "tts", "whisper", "audio", "moderation", "rerank"]

    public static func isChatModel(_ id: String) -> Bool {
        let lowered = id.lowercased()
        return !lowered.isEmpty && !excluded.contains { lowered.contains($0) }
    }

    public static func parse(_ data: Data) throws -> [String] {
        struct Listing: Decodable {
            struct Model: Decodable { var id: String? }
            var data: [Model]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { throw BrainError.malformed }
        return Set(listing.data.compactMap(\.id)).filter(isChatModel).sorted()
    }

    public static func choices(_ models: [String], current: String) -> [String] {
        models.contains(current) ? models : [current] + models
    }
}

public struct BrainModelCache {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "pocketshell.brainModelList") {
        self.defaults = defaults
        self.key = key
    }

    public func models(for endpoint: URL) -> [String] {
        defaults.dictionary(forKey: key)?[endpoint.absoluteString] as? [String] ?? []
    }

    public func save(_ models: [String], for endpoint: URL) {
        defaults.set([endpoint.absoluteString: models], forKey: key)
    }
}

public enum ModelCheck: Equatable, Sendable {
    case works(TimeInterval)
    case failed(String)

    public var note: String {
        switch self {
        case .works(let seconds): "Works, answered in \(String(format: "%.1f", seconds)) s"
        case .failed(let reason): reason
        }
    }
}

extension BrainError {
    public var note: String { note(resource: "Model list") }

    func note(resource: String) -> String {
        switch self {
        case .notConfigured: return "Add the endpoint to load its models"
        case .unauthorized: return "The endpoint rejected the API key"
        case .modelRefused(let detail): return Self.readable(detail) ?? spoken
        case .unreachable(let reason): return Self.clipped("No connection: \(reason)")
        case .timeout: return "The endpoint did not answer in time"
        case .http(401, _): return "API key missing or rejected (HTTP 401). Check the key."
        case .http(let code, let message):
            if let message = Self.readable(message) { return Self.clipped("HTTP \(code): \(message)") }
            switch code {
            case 200..<300: return "Unexpected answer (HTTP \(code)). Check the endpoint address."
            case 403: return "API key missing or rejected (HTTP 403). Check the key."
            case 404: return "\(resource) not found (HTTP 404). Check the endpoint address."
            case 429: return "Rate limit reached (HTTP 429). Try again later."
            case 500...: return "Server error (HTTP \(code)). Try again later."
            default: return "Request failed (HTTP \(code)). Check the endpoint address."
            }
        case .api(let message): return Self.readable(message) ?? "The endpoint reported an error"
        case .malformed: return "The endpoint sent an answer that is not readable"
        }
    }

    private static func readable(_ message: String) -> String? {
        let text = message.components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters))
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !text.isEmpty, text.range(of: "<[/!?A-Za-z]", options: .regularExpression) == nil else { return nil }
        return clipped(text)
    }

    private static func clipped(_ text: String) -> String {
        text.count > 80 ? text.prefix(79) + "…" : text
    }
}

extension OpenAIChatClient {
    public func models() async throws -> [String] {
        try await send(warmUpRequest, read: BrainModelList.parse)
    }

    public func check() async -> ModelCheck {
        let start = ContinuousClock.now
        do {
            let request = try request([.user("Reply with the word OK.")], tools: AgentToolbox.definitions)
            try await send(request) { body in
                var parser = SSEParser()
                var assembler = ChatStreamAssembler()
                var replied = false
                for data in parser.feed(body) + parser.finish() {
                    for event in try assembler.consume(data) {
                        if case .finished = event { continue }
                        replied = true
                    }
                }
                guard replied else { throw BrainError.malformed }
            }
            return .works((ContinuousClock.now - start) / .seconds(1))
        } catch {
            return .failed((Self.map(error) as? BrainError)?.note(resource: "Chat address") ?? "Cancelled")
        }
    }

    static func serverMessage(_ body: Data) -> String {
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        return (object?["error"] as? [String: Any])?["message"] as? String ?? object?["error"] as? String
            ?? object?["message"] as? String ?? ""
    }

    private func withoutKey(_ message: String) -> String {
        message.replacingOccurrences(of: apiKey, with: "…")
    }

    private func send<Answer>(_ request: URLRequest, read: (Data) throws -> Answer) async throws -> Answer {
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            let failure = BrainError.http(status, withoutKey(Self.serverMessage(data)))
            guard (200..<300).contains(status) else { throw failure }
            do {
                return try read(data)
            } catch BrainError.malformed {
                throw failure
            }
        } catch BrainError.api(let message) {
            throw BrainError.api(withoutKey(message))
        } catch {
            throw Self.map(error)
        }
    }
}
