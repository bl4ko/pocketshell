import Foundation
import Models

/// Herdr has one saved machine selection per host, and every new client starts on it. A PocketShell client gets its
/// own state folder instead: it always starts on its own server, and the selection file there says what it shows.
enum HerdrClient {
    struct Shown: Equatable {
        var machineID: String?
        /// The client had to start its server, so it uses the host's shared selection. A new attach gets its own.
        var isShared = false
    }

    private static let state = "${XDG_STATE_HOME:-$HOME/.local/state}"

    /// The private state home goes only to a client of a running server: a server started with it would pass it on to
    /// every pane.
    static func attachCommand(herdr: String, tag: String) -> String {
        script(
            """
            clients="\(state)/pocketshell/herdr"; real="\(state)/herdr"
            for old in "$clients"/*.*; do
              [ -d "$old" ] && ! kill -0 "${old##*.}" 2>/dev/null && rm -rf "$old"
            done
            own="$clients/\(tag).$$"
            if (umask 077; mkdir -p "$own"); then
              if \(herdr) status server --json 2>/dev/null | grep -q '"running": *true' \\
                && mkdir -p "$own/herdr/client" "$real/client/ssh-metadata" "$real/client-shell" \\
                && ln -s "$real/client-shell" "$own/herdr/client-shell" \\
                && ln -s "$real/client/ssh-metadata" "$own/herdr/client/ssh-metadata" \\
                && ln -s "$real/client/endpoints.json" "$own/herdr/client/endpoints.json"; then
                export XDG_STATE_HOME="$own"
              else
                : >"$own/shared"
              fi
            fi
            \(herdr)
            """)
    }

    static func shownCommand(tag: String) -> String {
        script(
            """
            for own in "\(state)/pocketshell/herdr/\(tag)".*; do
              kind=own; file="$own/herdr/client/endpoint-selection.json"
              if [ -e "$own/shared" ]; then
                kind=shared; file="\(state)/herdr/client/endpoint-selection.json"
              fi
              id=$([ -f "$file" ] && tr -d " \\n" <"$file" | sed -n "s/.*\\"selected_profile\\":\\"\\([^\\"]*\\)\\".*/\\1/p")
              echo "@@shown:\(tag):$kind:$id@@"
            done
            """)
    }

    /// Splits the line of `shownCommand` from the output of the command that ran after it. Nil when the line is
    /// missing or belongs to an earlier client.
    static func parseShown(_ output: String, tag: String) -> (shown: Shown, rest: String)? {
        let prefix = "@@shown:\(tag):"
        guard let start = output.range(of: prefix)?.upperBound,
            let end = output[start...].firstIndex(of: "\n")
        else { return nil }
        let fields = output[start..<end].split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2, fields[1].hasSuffix("@@") else { return nil }
        let id = String(fields[1].dropLast(2))
        return (
            Shown(machineID: id.isEmpty ? nil : id, isShared: fields[0] == "shared"),
            String(output[output.index(after: end)...])
        )
    }

    private static func script(_ body: String) -> String { "sh -c \(Herdr.shellQuote(body))" }
}

/// What the Herdr client of one tab shows. The client can switch to a saved machine by itself (its own sidebar), and
/// then every control has to follow it, or bring it back.
@MainActor
public final class HerdrScreen {
    public typealias Exec = @MainActor (String) async -> String?

    public enum Jump: Equatable, Sendable {
        case shown
        case needsOwnTab
        case failed(String)
    }

    /// The server the tab belongs to.
    public private(set) var own: HerdrServer?
    /// The saved machine that a client of `own` shows instead of it.
    public private(set) var machine: HerdrMachine?
    private var tag: String?
    private var resolved: (id: String, machine: HerdrMachine?)?
    private var isShared = false
    private var leftShared = false

    public init() {}

    public var server: HerdrServer? { machine.map(HerdrServer.machine) ?? own }

    public func attachCommand(to own: HerdrServer, tag: String) -> String {
        self.own = own
        machine = nil
        resolved = nil
        isShared = false
        self.tag = own.machine == nil ? tag : nil
        let command = Herdr.attachCommand(session: own)
        return own.machine == nil ? HerdrClient.attachCommand(herdr: command, tag: tag) : command
    }

    /// True once when the client uses the host's shared selection and that is a machine.
    public func takeNeedsPrivateClient() -> Bool {
        guard isShared, machine != nil, !leftShared else { return false }
        leftShared = true
        return true
    }

    /// Runs `command` and reads what the client shows in the same round trip. Nil when either is unknown.
    public func read(_ command: String, exec: Exec) async -> String? {
        guard let tag else { return await exec(command) }
        if let output = await exec("\(HerdrClient.shownCommand(tag: tag)); (\(command)) || true") {
            return await note(output, tag: tag, exec: exec)
        }
        // A machine that does not answer must not hide that the client left it.
        if machine != nil, let output = await exec(HerdrClient.shownCommand(tag: tag)) {
            _ = await note(output, tag: tag, exec: exec)
        }
        return nil
    }

    /// Focuses something on `target` and makes sure that this tab shows it.
    public func jump(
        to target: HerdrServer, _ command: String, exec: Exec, reattach: @MainActor () async -> Bool
    ) async -> Jump {
        guard let tag else {
            guard await exec(command) != nil else { return Self.notFocused }
            return target.key == own?.key ? .shown : .needsOwnTab
        }
        guard let output = await exec("{ \(command); } >/dev/null && \(HerdrClient.shownCommand(tag: tag))") else {
            return Self.notFocused
        }
        guard await note(output, tag: tag, exec: exec) != nil else {
            return .failed("PocketShell could not read which machine Herdr shows. Try again.")
        }
        if target.key == server?.key { return .shown }
        guard target.key == own?.key else { return .needsOwnTab }
        let label = machine?.label ?? "another machine"
        guard await reattach() else {
            return .failed("Herdr switched, but this tab could not come back from \(label). Reconnect the tab.")
        }
        return .shown
    }

    private static let notFocused = Jump.failed("Herdr did not switch. The target may have closed.")

    private func note(_ output: String, tag: String, exec: Exec) async -> String? {
        guard let (shown, rest) = HerdrClient.parseShown(output, tag: tag) else { return nil }
        var found: HerdrMachine?
        if let id = shown.machineID {
            if let resolved, resolved.id == id {
                found = resolved.machine
            } else {
                guard let list = await exec(Herdr.listMachinesCommand()) else { return nil }
                // Herdr itself falls back to its own server when the selected machine is gone or disabled.
                found = Herdr.parseMachines(list).first { $0.id == id }
            }
        }
        guard tag == self.tag else { return nil }
        if let id = shown.machineID { resolved = (id, found) }
        machine = found
        isShared = shown.isShared
        if !shown.isShared { leftShared = false }
        return rest
    }
}
