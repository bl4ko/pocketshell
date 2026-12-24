import Foundation
import Testing

@testable import TmuxKit

@Test func attachCommandSwapsTheDefaultShellOnlyAroundTheGroupedSession() throws {
    let parts = Tmux.attachCommand(session: "a,b}#", windowIndex: nil, clientTag: "ab12cd")
        .components(separatedBy: " \\; ")
    let created = try #require(parts.firstIndex { $0.hasPrefix("new-session -d -t 'a,b}#'") })
    #expect(created == 2)
    #expect(parts[0] == "\(Tmux.tmux) -u \(Tmux.restoreShellSwap)")
    let base = "a#,b#}##"
    #expect(
        parts[1].hasPrefix(
            "if-shell -F '#{S:#{?#{||:#{==:#{session_name},\(base)},#{==:#{session_group},\(base)}},1,}}' "))
    #expect(parts[1].hasSuffix(Tmux.shellQuote(Tmux.swapShell)))
    #expect(parts[2].hasSuffix("-s 'a,b}##-psh-ab12cd'"))
    #expect(parts[3] == Tmux.restoreShellSwap)
    #expect(parts[4] == "attach-session -t 'a,b}#-psh-ab12cd'")
}

@Test func cleanupClonesCommandRestoresAnAbortedShellSwapFirst() {
    #expect(Tmux.cleanupClonesCommand().hasPrefix("\(Tmux.tmux) \(Tmux.restoreShellSwap) 2>/dev/null; "))
}

#if os(macOS)
    private func hasTmux() -> Bool {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].contains {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    private func run(_ command: String, _ environment: [String: String]) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        while process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func eventually(_ check: () async throws -> Bool) async throws -> Bool {
        for _ in 0..<250 {
            if try await check() { return true }
            try await Task.sleep(for: .milliseconds(40))
        }
        return false
    }

    private func survivors(of pids: [pid_t]) async -> [pid_t] {
        var left = pids.filter { kill($0, 0) == 0 }
        for _ in 0..<200 where !left.isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
            left = left.filter { kill($0, 0) == 0 }
        }
        for pid in left { kill(pid, SIGKILL) }
        return left
    }

    private func runWithPrivateServer(_ command: String, home: URL) async throws -> String {
        let environment = [
            "HOME": home.path, "TMUX_TMPDIR": home.path, "SHELL": "/bin/sh", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        return try await run("set -e\ntrap '\(Tmux.tmux) kill-server' EXIT\n" + command, environment)
    }

    @Test(.enabled(if: hasTmux()), .timeLimit(.minutes(1)))
    func recentDirectoryReusesOnlyItsExactSession() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("psh-\(UUID().uuidString.prefix(8))")
        let folder = home.appendingPathComponent("project's.app#P#[dev]")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let target = Tmux.directorySession(folder.path)
        let missing = Tmux.directorySession(home.appendingPathComponent("project").path)
        let window = Tmux.newWindowCommand(session: target.name, directory: "~/\(folder.lastPathComponent)")
        let session = Tmux.shellQuote("=" + target.name)
        let output = try await runWithPrivateServer(
            """
            \(target.command)
            \(Tmux.tmux) display-message -p -t \(session): '#{pane_start_path}'
            \(target.command)
            \(Tmux.tmux) list-sessions -F '#{session_name}|#{session_windows}'
            if \(missing.command); then echo 'wrong prefix'; fi
            if \(Tmux.newSessionCommand(name: target.name)); then echo 'duplicate'; fi
            { \(window); } >/dev/null
            \(Tmux.tmux) display-message -p -t \(session): '#{pane_start_path}'
            \(Tmux.renameSessionCommand(from: target.name, to: "team#S##[new]"))
            \(Tmux.tmux) list-sessions -F '#{session_name}'
            """, home: home)
        #expect(output == "\(folder.path)\nproject's_app#P#[dev]|1\n\(folder.path)\nteam#S##[new]")
    }

    @Test(.enabled(if: hasTmux()), .timeLimit(.minutes(1)))
    func folderCreatesMissingDefaultSessionAndReturnsStableWindowIDs() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("psh-\(UUID().uuidString.prefix(8))")
        let folder = home.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let open = Tmux.newWindowCommand(session: "work", directory: folder.path)
        let output = try await runWithPrivateServer(
            """
            \(Tmux.tmux) -f /dev/null new-session -d -s works
            \(open)
            \(open)
            \(Tmux.tmux) list-windows -t '=work' -F '#{window_id}|#{pane_start_path}'
            \(Tmux.tmux) list-windows -t '=works' -F '#{session_name}'
            """, home: home)
        let windows = Tmux.parseWindows(output)
        try #require(windows.count == 2)
        let first = try #require(windows[0].windowID)
        let second = try #require(windows[1].windowID)
        #expect(first != second)
        #expect(output.hasSuffix("\(first)|\(folder.path)\n\(second)|\(folder.path)\nworks"))
    }

    @Test(.enabled(if: hasTmux()))
    func groupedAttachStartsNoLoginShellAndKeepsTheUserDefaults() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "psh-attach-\(UUID().uuidString.prefix(8))")
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("tmux"), withIntermediateDirectories: true)
        let shell = bin.appendingPathComponent("login-shell").path
        try "#!/bin/sh\nexec /bin/sh \"$@\"\n".write(toFile: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell)
        let environment = [
            "HOME": home.path, "TMUX_TMPDIR": home.appendingPathComponent("tmux").path, "TMPDIR": home.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh", "TERM": "xterm-256color",
        ]
        let tmux = Tmux.tmux
        let userCommand = "exec \(shell) -l # #{pane_id}"
        let attach = Process()
        var server: pid_t?

        func spawnedUserShells() throws -> Int {
            let logs = try FileManager.default.contentsOfDirectory(atPath: home.path)
                .filter { $0.hasPrefix("tmux-server-") }
            return try logs.reduce(0) { count, log in
                let text = try String(contentsOf: home.appendingPathComponent(log), encoding: .utf8)
                return count + text.components(separatedBy: "\n").filter { $0.hasSuffix("shell=\(shell)") }.count
            }
        }

        func body() async throws {
            _ = try await run(
                "cd '\(home.path)' && \(tmux) -v -f /dev/null new-session -d -s work -n one 'sleep 600'"
                    + " \\; new-window -d -t work -n two 'sleep 600'"
                    + " \\; new-session -d -s work-psh-deadbeef 'sleep 600'"
                    + " \\; set-option -g default-shell '\(shell)' \\; set-option -g default-command '\(userCommand)'",
                environment)
            server = pid_t(try await run("\(tmux) display-message -p '#{pid}'", environment))

            _ = try await run(Tmux.attachCommand(session: "work", windowIndex: 1, clientTag: "deadbeef"), environment)
            #expect(try await run("\(tmux) show-options -gv default-shell", environment) == "/bin/sh")
            _ = try await run("\(tmux) kill-session -t work-psh-deadbeef", environment)

            let clone = Tmux.cloneName(session: "work", clientTag: "0a1b2c3d")
            attach.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            attach.arguments = [
                "-q", "/dev/null", "/bin/sh", "-c",
                Tmux.attachCommand(session: "work", windowIndex: 1, clientTag: "0a1b2c3d"),
            ]
            attach.environment = environment
            attach.standardInput = Pipe()
            attach.standardOutput = FileHandle.nullDevice
            attach.standardError = FileHandle.nullDevice
            try attach.run()
            #expect(
                try await eventually {
                    try await run("\(tmux) list-clients -F '#{session_name}'", environment) == clone
                })

            let windows = "list-windows -F '#{window_id}' -t"
            #expect(
                try await run("\(tmux) \(windows) \(clone)", environment)
                    == (try await run("\(tmux) \(windows) work", environment)))
            #expect(try await run("\(tmux) show-options -gv default-shell", environment) == shell)
            #expect(try await run("\(tmux) show-options -gv default-command", environment) == userCommand)
            #expect(!(try await run("\(tmux) show-options -g", environment)).contains("@psh"))
            #expect(try await run("\(tmux) show-options -v -t \(clone) status", environment) == "off")
            #expect(try spawnedUserShells() == 0)

            _ = try await run("\(tmux) new-window -d -t \(clone)", environment)
            #expect(try await eventually { try spawnedUserShells() == 1 })

            _ = try await run("\(tmux) detach-client -s \(clone)", environment)
            #expect(try await eventually { !attach.isRunning })
            #expect(
                try await eventually {
                    try await run("\(tmux) list-sessions -F '#{session_name}'", environment) == "work"
                })
        }

        var failure: (any Error)?
        do { try await body() } catch { failure = error }
        if attach.isRunning { attach.terminate() }
        var children = ""
        if let server { children = (try? await run("pgrep -P \(server); true", environment)) ?? "" }
        _ = try? await run("\(tmux) kill-server; true", environment)
        let leaked = await survivors(of: children.split(separator: "\n").compactMap { pid_t($0) })
        #expect(leaked.isEmpty, "tmux server children outlived kill-server: \(leaked)")
        try? FileManager.default.removeItem(at: home)
        if let failure { throw failure }
    }
#endif
