import Foundation
import Models
import Testing

@testable import HerdrKit

private let build = HerdrMachine(id: "0a1b", label: "build box", target: "build.example")
private let machineList = """
    [{"id":"0a1b","label":"build box","target":"build.example","session":"default","enabled":true},
     {"id":"0ff0","label":"old","target":"old.example","session":"default","enabled":false}]
    """

/// Answers like the host: which machine the client shows, and the output of the command after it.
@MainActor
private final class FakeHost {
    var shownID = ""
    var kind = "own"
    var tag = "tag1"
    var reachable = true
    var commandFails = false
    var commands: [String] = []
    var reattached = 0

    lazy var exec: HerdrScreen.Exec = { [unowned self] command in
        commands.append(command)
        guard reachable else { return nil }
        if command == Herdr.listMachinesCommand() { return machineList }
        let line = "@@shown:\(tag):\(kind):\(shownID)@@\n"
        if command.hasPrefix("{ ") { return commandFails ? nil : line }
        return command.contains("@@shown:") ? line + "output" : "output"
    }

    func screen(on own: HerdrServer = "default") -> HerdrScreen {
        let screen = HerdrScreen()
        _ = screen.attachCommand(to: own, tag: "tag1")
        return screen
    }

    func reattach(_ screen: HerdrScreen, works: Bool = true) -> @MainActor () async -> Bool {
        {
            self.reattached += 1
            guard works else { return false }
            _ = screen.attachCommand(to: screen.own ?? "default", tag: "tag2")
            return true
        }
    }
}

@MainActor
@Test func aJumpToTheTabsOwnServerBringsTheClientBackFromAnotherMachine() async {
    let host = FakeHost()
    host.shownID = build.id
    let screen = host.screen()

    let jump = await screen.jump(to: "default", "focus w1", exec: host.exec, reattach: host.reattach(screen))

    #expect(jump == .shown)
    #expect(host.commands.first?.hasPrefix("{ focus w1; } >/dev/null && ") == true)
    #expect(host.reattached == 1)
    #expect(screen.server == "default")
}

@MainActor
@Test func aJumpThatCannotBringTheClientBackNamesTheMachineOnScreen() async {
    let host = FakeHost()
    host.shownID = build.id
    let screen = host.screen()

    let jump = await screen.jump(
        to: "default", "focus w1", exec: host.exec, reattach: host.reattach(screen, works: false))

    guard case .failed(let message) = jump else {
        Issue.record("expected a failure, got \(jump)")
        return
    }
    #expect(message.contains("build box"))
    #expect(screen.server == .machine(build))
}

@MainActor
@Test func aJumpOnTheServerOnScreenKeepsTheClientAndAnotherMachineNeedsItsOwnTab() async {
    let host = FakeHost()
    let screen = host.screen()
    let reattach = host.reattach(screen)

    #expect(await screen.jump(to: "default", "focus w1", exec: host.exec, reattach: reattach) == .shown)
    #expect(await screen.jump(to: .machine(build), "focus w1", exec: host.exec, reattach: reattach) == .needsOwnTab)
    host.shownID = build.id
    #expect(await screen.jump(to: .machine(build), "focus w1", exec: host.exec, reattach: reattach) == .shown)
    #expect(host.reattached == 0)
}

@MainActor
@Test func aJumpWhoseTargetIsGoneFailsAndLeavesTheClientAlone() async {
    let host = FakeHost()
    host.shownID = build.id
    host.commandFails = true
    let screen = host.screen()

    let jump = await screen.jump(to: "default", "focus w9", exec: host.exec, reattach: host.reattach(screen))

    #expect(jump == .failed("Herdr did not switch. The target may have closed."))
    #expect(host.reattached == 0)
}

@MainActor
@Test func controlsFollowTheMachineTheClientShows() async {
    let host = FakeHost()
    let screen = host.screen()
    #expect(await screen.read("snapshot", exec: host.exec) == "output")
    #expect(screen.server == "default")

    host.shownID = build.id
    #expect(await screen.read("snapshot", exec: host.exec) == "output")
    #expect(screen.server == .machine(build))
    #expect(screen.own == "default")

    host.shownID = ""
    _ = await screen.read("snapshot", exec: host.exec)
    #expect(screen.server == "default")
}

@MainActor
@Test func aMachineThatDoesNotAnswerDoesNotHideThatTheClientLeftIt() async {
    let host = FakeHost()
    host.shownID = build.id
    let screen = host.screen()
    _ = await screen.read("snapshot", exec: host.exec)
    host.shownID = ""

    let output = await screen.read("snapshot") { command in
        command.contains("(snapshot)") ? nil : await host.exec(command)
    }

    #expect(output == nil)
    #expect(screen.server == "default")
}

@MainActor
@Test func aDisabledMachineAndAnAnswerForAnEarlierClientChangeNothing() async {
    let host = FakeHost()
    host.shownID = "0ff0"
    let screen = host.screen()
    #expect(await screen.read("snapshot", exec: host.exec) == "output")
    #expect(screen.server == "default")

    host.shownID = build.id
    host.tag = "tag0"
    #expect(await screen.read("snapshot", exec: host.exec) == nil)
    #expect(screen.server == "default")
}

@MainActor
@Test func aClientOnTheSharedSelectionIsReplacedOnce() async {
    let host = FakeHost()
    host.shownID = build.id
    host.kind = "shared"
    let screen = host.screen()
    #expect(!screen.takeNeedsPrivateClient())
    _ = await screen.read("snapshot", exec: host.exec)
    #expect(screen.takeNeedsPrivateClient())
    #expect(!screen.takeNeedsPrivateClient())

    host.kind = "own"
    _ = await screen.read("snapshot", exec: host.exec)
    #expect(!screen.takeNeedsPrivateClient())
}

@MainActor
@Test func aTabOfASavedMachineRunsPlainCommands() async {
    let host = FakeHost()
    let screen = HerdrScreen()
    let command = screen.attachCommand(to: .machine(build), tag: "tag1")
    #expect(command == Herdr.attachCommand(session: .machine(build)))

    let reattach = host.reattach(screen)
    #expect(await screen.jump(to: .machine(build), "focus w1", exec: host.exec, reattach: reattach) == .shown)
    #expect(await screen.jump(to: "default", "focus w1", exec: host.exec, reattach: reattach) == .needsOwnTab)
    #expect(host.commands == ["focus w1", "focus w1"])
}

#if os(macOS)
    /// A home folder whose shared Herdr state selects a machine, and a `herdr` that reports what a client would load.
    private struct FakeHome {
        let home: URL
        var state: URL { home.appending(path: ".local/state/herdr/client") }
        var clients: URL { home.appending(path: ".local/state/pocketshell/herdr") }
        var herdr: String { "'\(home.path)/bin/herdr'" }
        static let selection = #"{"version": 1, "selected_profile": "0a1b"}"#

        init(running: Bool, client: String = "") throws {
            home = FileManager.default.temporaryDirectory.appending(path: "herdr client \(UUID().uuidString)")
            let bin = home.appending(path: "bin")
            for folder in [bin, state] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try Self.selection.write(to: selection, atomically: true, encoding: .utf8)
            try "CATALOG".write(to: state.appending(path: "endpoints.json"), atomically: true, encoding: .utf8)
            let stub = bin.appending(path: "herdr")
            try """
            #!/bin/sh
            if [ "$1" = status ]; then echo '{"running":\(running)}'; exit; fi
            state="${XDG_STATE_HOME:-$HOME/.local/state}/herdr/client"
            echo "env=${XDG_STATE_HOME:+private} catalog=$(cat "$state/endpoints.json")"
            echo "selection=$(cat "$state/endpoint-selection.json" 2>/dev/null)"
            \(client)
            """.write(to: stub, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        }

        var selection: URL { state.appending(path: "endpoint-selection.json") }

        func run(_ command: String) async throws -> String {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/zsh")
            process.arguments = ["-fc", command]
            process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            while process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }

        func remove() { try? FileManager.default.removeItem(at: home) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewClientIgnoresTheHostsSelectionAndLeavesItAlone() async throws {
        let host = try FakeHome(running: true)
        defer { host.remove() }

        let output = try await host.run(HerdrClient.attachCommand(herdr: host.herdr, tag: "tag1"))

        #expect(output == "env=private catalog=CATALOG\nselection=\n")
        #expect(try String(contentsOf: host.selection, encoding: .utf8) == FakeHome.selection)
    }

    @Test(.timeLimit(.minutes(1)))
    func theShownMachineComesFromTheClientsOwnSelection() async throws {
        let own = "$XDG_STATE_HOME/herdr/client/endpoint-selection.json"
        let shown = HerdrClient.shownCommand(tag: "tag1").replacingOccurrences(of: "'", with: "'\\''")
        let host = try FakeHome(
            running: true,
            client: """
                shown() { env -u XDG_STATE_HOME sh -c '\(shown)'; }
                shown
                printf '{\\n  "version": 1,\\n  "selected_profile": "77aa"\\n}' >"\(own)"
                shown
                printf '{\\n  "version": 1,\\n  "selected_profile": null\\n}' >"\(own)"
                shown
                """)
        defer { host.remove() }

        let output = try await host.run(HerdrClient.attachCommand(herdr: host.herdr, tag: "tag1"))
        let lines = output.split(separator: "\n").suffix(3).map { "\($0)\n" }

        #expect(
            lines.map { HerdrClient.parseShown($0, tag: "tag1")?.shown }
                == [.init(machineID: nil), .init(machineID: "77aa"), .init(machineID: nil)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aServerThatTheClientStartsDoesNotGetThePrivateState() async throws {
        let host = try FakeHome(running: false)
        defer { host.remove() }

        let output = try await host.run(HerdrClient.attachCommand(herdr: host.herdr, tag: "tag1"))
        #expect(output == "env= catalog=CATALOG\nselection=\(FakeHome.selection)\n")

        let shown = try await host.run(HerdrClient.shownCommand(tag: "tag1") + "; echo rest")
        #expect(HerdrClient.parseShown(shown, tag: "tag1")?.shown == .init(machineID: "0a1b", isShared: true))
        #expect(HerdrClient.parseShown(shown, tag: "tag1")?.rest == "rest\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func attachingRemovesOnlyTheStateOfEndedClients() async throws {
        let host = try FakeHome(running: true)
        defer { host.remove() }
        _ = try await host.run(HerdrClient.attachCommand(herdr: host.herdr, tag: "ended"))
        let live = "live.\(ProcessInfo.processInfo.processIdentifier)"
        try FileManager.default.createDirectory(
            at: host.clients.appending(path: live), withIntermediateDirectories: true)

        _ = try await host.run(HerdrClient.attachCommand(herdr: host.herdr, tag: "next"))

        let left = try FileManager.default.contentsOfDirectory(atPath: host.clients.path)
        #expect(Set(left.map { $0.prefix { $0 != "." } }) == ["live", "next"])
        #expect(try String(contentsOf: host.state.appending(path: "endpoints.json"), encoding: .utf8) == "CATALOG")
    }
#endif
