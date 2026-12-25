import Foundation
import Testing

@testable import BrainKit

final class StubProtocol: URLProtocol, @unchecked Sendable {
    typealias Reply = @Sendable (URLRequest) -> Result<(Int, String), URLError>
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]

    static func client(_ host: String, key: String = "sk-test", model: String = "m", reply: @escaping Reply)
        -> OpenAIChatClient
    {
        lock.withLock { replies[host] = reply }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return OpenAIChatClient(
            baseURL: URL(string: "https://\(host)/v1")!, apiKey: key, model: model,
            session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let reply = Self.lock.withLock { Self.replies[request.url?.host ?? ""] }
        switch reply?(request) {
        case .success((let status, let body)):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error): client?.urlProtocol(self, didFailWithError: error)
        case nil: client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
        }
    }
}

private let catalog = """
    {"object":"list","data":[{"id":"gpt-6-luna","object":"model"},{"id":"claude-opus-5-5"},
    {"id":"text-embedding-4"},{"id":"gpt-image-2"},{"id":"TTS-1-hd"},{"id":"whisper-2"},{"id":"gpt-audio"},
    {"id":"omni-moderation"},{"id":"rerank-v4"},{"id":"claude-opus-5-5"},{"id":""},{"object":"model"}]}
    """

@Test func modelListKeepsSortedChatModels() throws {
    #expect(try BrainModelList.parse(Data(catalog.utf8)) == ["claude-opus-5-5", "gpt-6-luna"])
    #expect(try BrainModelList.parse(Data(#"{"data":[]}"#.utf8)).isEmpty)
    #expect(throws: BrainError.malformed) { try BrainModelList.parse(Data("<html>".utf8)) }
}

@Test func currentModelIsAlwaysAChoice() {
    #expect(BrainModelList.choices(["a", "b"], current: "b") == ["a", "b"])
    #expect(BrainModelList.choices(["a", "b"], current: "mine") == ["mine", "a", "b"])
    #expect(BrainModelList.choices([], current: "mine") == ["mine"])
}

@Test func modelCacheKeepsTheLastListOfOneEndpoint() throws {
    let suite = "brain-model-cache-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = URL(string: "https://one.example.test/v1")!
    let second = URL(string: "https://two.example.test/v1")!
    let cache = BrainModelCache(defaults: defaults)
    #expect(cache.models(for: first).isEmpty)
    cache.save(["a", "b"], for: first)
    #expect(BrainModelCache(defaults: defaults).models(for: first) == ["a", "b"])
    #expect(cache.models(for: second).isEmpty)
    cache.save(["c"], for: second)
    #expect(cache.models(for: first).isEmpty)
}

@Test func modelsAreFetchedFromTheEndpointWithTheKey() async throws {
    let client = StubProtocol.client("list.example.test") { request in
        guard request.url?.path == "/v1/models", request.httpMethod == "GET",
            request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test"
        else { return .success((500, "")) }
        return .success((200, catalog))
    }
    #expect(try await client.models() == ["claude-opus-5-5", "gpt-6-luna"])
}

@Test(arguments: [401, 403])
func modelListReportsARejectedKey(status: Int) async {
    let client = StubProtocol.client("denied\(status).example.test") { _ in
        .success((status, #"{"error":{"message":"bad key"}}"#))
    }
    await #expect(throws: BrainError.http(status, "bad key")) { try await client.models() }
    #expect(BrainError.http(401, "bad key").note == "API key missing or rejected (HTTP 401). Check the key.")
    #expect(BrainError.http(403, "").note == "API key missing or rejected (HTTP 403). Check the key.")
    #expect(BrainError.http(403, "no access").note == "HTTP 403: no access")
}

@Test func modelListReportsNetworkAndServerErrors() async {
    let offline = StubProtocol.client("offline.example.test") { _ in .failure(URLError(.notConnectedToInternet)) }
    do {
        _ = try await offline.models()
        Issue.record("an offline endpoint returned a model list")
    } catch {
        guard case .unreachable = error as? BrainError else {
            Issue.record("unexpected error \(error)")
            return
        }
        #expect((error as? BrainError)?.note == "No connection: this device is offline")
    }
    let slow = StubProtocol.client("slow.example.test") { _ in .failure(URLError(.timedOut)) }
    await #expect(throws: BrainError.timeout) { try await slow.models() }
}

private let errorPage = """
    <!doctype html><html lang=en><head><meta charset=utf-8><title>Example Domain</title><style>body{color:#111}
    """

@Test(arguments: [
    (404, errorPage, "Model list not found (HTTP 404). Check the endpoint address."),
    (200, errorPage, "Unexpected answer (HTTP 200). Check the endpoint address."),
    (404, "", "Model list not found (HTTP 404). Check the endpoint address."),
    (404, "Not Found\n", "Model list not found (HTTP 404). Check the endpoint address."),
    (400, "{\"error\":{\"message\":\"bad\\u0007\\n  request\"}}", "HTTP 400: bad request"),
    (400, #"{"error":{"message":"needs 1 < 2"}}"#, "HTTP 400: needs 1 < 2"),
    (418, errorPage, "Request failed (HTTP 418). Check the endpoint address."),
    (429, "", "Rate limit reached (HTTP 429). Try again later."),
    (429, #"{"error":{"message":"quota used up"}}"#, "HTTP 429: quota used up"),
    (502, #"{"error":{"message":"<html>Bad Gateway</html>"}}"#, "Server error (HTTP 502). Try again later."),
    (503, String(repeating: "x", count: 100_000), "Server error (HTTP 503). Try again later."),
    (401, #"{"error":{"message":"bad key sk-test"}}"#, "API key missing or rejected (HTTP 401). Check the key."),
    (403, #"{"error":{"message":"sk-test has no access"}}"#, "HTTP 403: … has no access"),
])
func modelListErrorsAreShortAndReadable(status: Int, body: String, note: String) async {
    let client = StubProtocol.client("readable\(UUID().uuidString).example.test".lowercased()) { _ in
        .success((status, body))
    }
    do {
        _ = try await client.models()
        Issue.record("a failed request returned a model list")
    } catch {
        #expect((error as? BrainError)?.note == note)
    }
}

@Test func longServerMessagesAreClipped() {
    let long = String(repeating: "word ", count: 20_000)
    for error in [BrainError.http(400, long), .api(long), .unreachable(long)] {
        #expect(error.note.count == 80)
        #expect(error.note.hasSuffix("…"))
    }
}

@Test(arguments: [
    URLError.Code.cannotFindHost, .cannotConnectToHost, .notConnectedToInternet, .serverCertificateUntrusted,
    .appTransportSecurityRequiresSecureConnection,
])
func connectionErrorsFitTwoLines(code: URLError.Code) throws {
    let note = try #require(OpenAIChatClient.map(URLError(code)) as? BrainError).note
    #expect(note.hasPrefix("No connection: "))
    #expect(!note.hasSuffix("…"))
}

@Test func checkMapsErrorsLikeTheModelList() async {
    let missing = StubProtocol.client("checkmissing.example.test") { _ in .success((404, errorPage)) }
    #expect(await missing.check() == .failed("Chat address not found (HTTP 404). Check the endpoint address."))
    let page = StubProtocol.client("checkpage.example.test") { _ in .success((200, errorPage)) }
    #expect(await page.check() == .failed("Unexpected answer (HTTP 200). Check the endpoint address."))
    let echo = StubProtocol.client("checkecho.example.test") { _ in
        .success((200, "data: {\"error\":{\"message\":\"key sk-test is blocked\"}}\n\n"))
    }
    #expect(await echo.check() == .failed("key … is blocked"))
}

@Test func checkSendsTheVoiceRequestAndReportsTheResponseTime() async throws {
    let client = StubProtocol.client("works.example.test", model: "gpt-6-luna") { request in
        guard request.url?.path == "/v1/chat/completions", request.httpMethod == "POST",
            request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test"
        else { return .success((500, "")) }
        return .success((200, "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"OK\"}}]}\n\ndata: [DONE]\n\n"))
    }
    guard case .works(let seconds) = await client.check() else {
        Issue.record("the check failed")
        return
    }
    #expect(seconds >= 0 && seconds < 10)
    #expect(ModelCheck.works(0.84).note == "Works, answered in 0.8 s")
    let body = try #require(try client.request([.user("hi")], tools: AgentToolbox.definitions).httpBody)
    let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(Set(object.keys) == ["model", "messages", "stream", "tools"])
}

@Test func checkShowsTheServerMessageOfARefusedModel() async {
    let denied = StubProtocol.client("refused.example.test") { _ in
        .success(
            (
                403,
                #"{"error":{"message":"this client key cannot use this model","type":"permission_error","code":"provider_not_allowed"}}"#
            ))
    }
    #expect(await denied.check() == .failed("HTTP 403: this client key cannot use this model"))
    let unknown = StubProtocol.client("unknown.example.test") { _ in
        .success((400, #"{"error":{"message":"unknown provider for model nope","code":"model_not_found"}}"#))
    }
    #expect(await unknown.check() == .failed("HTTP 400: unknown provider for model nope"))
    let plain = StubProtocol.client("plain.example.test") { _ in .success((500, #"{"error":"upstream down"}"#)) }
    #expect(await plain.check() == .failed("HTTP 500: upstream down"))
}

@Test func checkFailsWithoutAReplyStream() async {
    let silent = StubProtocol.client("silent.example.test") { _ in
        .success((200, #"{"choices":[{"message":{"content":"OK"}}]}"#))
    }
    #expect(await silent.check() == .failed("Unexpected answer (HTTP 200). Check the endpoint address."))
    let broken = StubProtocol.client("broken.example.test") { _ in
        .success((200, "data: {\"error\":{\"message\":\"model overloaded\"}}\n\n"))
    }
    #expect(await broken.check() == .failed("model overloaded"))
    let slow = StubProtocol.client("slowcheck.example.test") { _ in .failure(URLError(.timedOut)) }
    #expect(await slow.check() == .failed("The endpoint did not answer in time"))
}
