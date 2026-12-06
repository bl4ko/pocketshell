import Foundation
import Testing

@testable import Models

@Test func hostConfigGroupRoundTripsAndDefaultsNil() throws {
    var host = HostConfig(name: "m", hostname: "h", username: "u", keyTag: "k")
    #expect(host.group == nil)
    host.group = "homelab"
    let data = try JSONEncoder().encode(host)
    let decoded = try JSONDecoder().decode(HostConfig.self, from: data)
    #expect(decoded.group == "homelab")

    let legacy = Data(
        #"{"id":"00000000-0000-0000-0000-000000000001","name":"a","hostname":"b","port":22,"username":"c","keyTag":"d"}"#
            .utf8)
    let old = try JSONDecoder().decode(HostConfig.self, from: legacy)
    #expect(old.group == nil)
    #expect(old.alternateHostnames == nil)
}

@Test func hostConfigProvidesUniqueOrderedHostnames() {
    let host = HostConfig(
        name: "server", hostname: "192.0.2.1", username: "alice", keyTag: "key",
        alternateHostnames: ["server.tailnet", "192.0.2.1", " server.lan "])
    #expect(host.hostnames == ["192.0.2.1", "server.tailnet", "server.lan"])
}

@Test func defaultToolbarHasEscCtrlTabArrows() {
    let labels = ToolbarKey.defaults.map(\.label)
    #expect(labels.contains("esc"))
    #expect(labels.contains("ctrl"))
    #expect(labels.contains("tab"))
    #expect(ToolbarKey.defaults.contains { $0.action == .arrowUp })
}

@Test func defaultToolbarHasTermiusQuickKeys() {
    let actions = ToolbarKey.defaults.map(\.action)
    #expect(actions.contains(.sequence("\u{03}")))
    #expect(actions.contains(.sequence("\u{04}")))
    #expect(actions.contains(.sequence("\u{1a}")))
    #expect(actions.contains(.sequence("\u{1b}[H")))
    #expect(actions.contains(.sequence("\u{1b}[F")))
    #expect(actions.contains(.sequence("\u{1b}[5~")))
    #expect(actions.contains(.sequence("\u{1b}[6~")))
    #expect(actions.contains(.sequence("/")))
    #expect(actions.contains(.sequence("-")))
}

@Test func pinnedActionsExcludedFromScrollRow() {
    let scroll = ToolbarKey.scrollRow(from: ToolbarKey.defaults)
    let actions = scroll.map(\.action)
    #expect(!actions.contains(.escape))
    #expect(!actions.contains(.ctrlModifier))
    #expect(!actions.contains(.arrowUp))
    #expect(!actions.contains(.arrowDown))
    #expect(!actions.contains(.arrowLeft))
    #expect(!actions.contains(.arrowRight))
    #expect(actions.contains(.tab))
    #expect(actions.contains(.sequence("\u{03}")))
}

@Test func voiceActivityStateHasAGlyphAndLabelForEveryStatusAndRoundTrips() throws {
    let symbols = Set(VoiceActivityState.Status.allCases.map(\.symbol))
    #expect(symbols.count == VoiceActivityState.Status.allCases.count)
    #expect(VoiceActivityState.Status.allCases.allSatisfy { !$0.label.isEmpty })
    let state = VoiceActivityState(status: .hearing, caption: "run the tests", muted: false)
    let decoded = try JSONDecoder().decode(VoiceActivityState.self, from: JSONEncoder().encode(state))
    #expect(decoded == state)
    #expect(VoiceActivityState.line("a\n b") == "a b")
    #expect(VoiceActivityState.line("one two three four", limit: 9) == "…four")
}
