import Foundation
import KeyKit
import Models
import SSHKit
import Testing

@testable import pocketshell

@MainActor
struct ComposerDraftTests {
    private let host = HostConfig(name: "draft", hostname: "draft", username: "u", keyTag: "k")

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "composer-draft-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    private func controller(defaults: UserDefaults, knownHostsFile: URL) -> ConnectionController {
        ConnectionController(
            host: host, key: .software(.init()),
            knownHosts: KnownHostsStore(fileURL: knownHostsFile),
            defaults: defaults)
    }

    @Test func closingTheComposerDiscardsADictatedDraft() {
        let (defaults, suite) = makeDefaults()
        let kh = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: kh)
        }
        let first = controller(defaults: defaults, knownHostsFile: kh)
        first.composerVisible = true
        first.composerDraft = "I'm still getting asked to confirm pasting.  Speech text is"
        first.composerVisible = false
        #expect(first.composerDraft.isEmpty)

        let relaunched = controller(defaults: defaults, knownHostsFile: kh)
        #expect(relaunched.composerDraft.isEmpty)
        #expect(!relaunched.composerVisible)
    }

    @Test func anOpenDraftSurvivesTheScreenBeingRebuilt() {
        let (defaults, suite) = makeDefaults()
        let kh = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: kh)
        }
        let first = controller(defaults: defaults, knownHostsFile: kh)
        first.composerVisible = true
        first.composerDraft = "half written"

        let rebuilt = controller(defaults: defaults, knownHostsFile: kh)
        #expect(rebuilt.composerDraft == "half written")
        #expect(rebuilt.composerVisible)
    }
}
