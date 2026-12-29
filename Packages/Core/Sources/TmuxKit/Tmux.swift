import Foundation
import Models

public struct TmuxWindow: Equatable, Hashable, Sendable, Identifiable {
    public var index: Int
    public var name: String
    public var active: Bool
    public var windowID: String?
    public var command: String?
    public var title: String?

    public var id: Int { index }

    public var shownName: String { title ?? name }

    public init(
        index: Int, name: String, active: Bool, windowID: String? = nil, command: String? = nil, title: String? = nil
    ) {
        self.index = index
        self.name = name
        self.active = active
        self.windowID = windowID
        self.command = command
        self.title = title
    }
}

public struct TmuxSession: Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var windows: Int
    public var attached: Bool
    public var group: String?

    public var id: String { name }

    public init(name: String, windows: Int, attached: Bool, group: String? = nil) {
        self.name = name
        self.windows = windows
        self.attached = attached
        self.group = group
    }
}

public struct TmuxPaneSnapshot: Equatable, Sendable {
    public var windowIndex: Int
    public var windowName: String
    public var command: String
    public var text: String
    public var windowID: String?

    public init(windowIndex: Int, windowName: String, command: String, text: String, windowID: String? = nil) {
        self.windowIndex = windowIndex
        self.windowName = windowName
        self.command = command
        self.text = text
        self.windowID = windowID
    }
}

public struct TmuxPaneMetadata: Equatable, Sendable {
    public var windowIndex: Int
    public var windowName: String
    public var command: String
    public var windowID: String?

    public init(windowIndex: Int, windowName: String, command: String, windowID: String? = nil) {
        self.windowIndex = windowIndex
        self.windowName = windowName
        self.command = command
        self.windowID = windowID
    }
}

public struct TmuxDeltaPaneCaptures: Equatable, Sendable {
    public var captures: [Int: String]
    public var hashes: [Int: String]

    public init(captures: [Int: String], hashes: [Int: String]) {
        self.captures = captures
        self.hashes = hashes
    }
}

public enum AgentStatus: Equatable, Sendable {
    case busy
    case waiting
    case idle

    static let waitingMarkers = [
        "do you want",
        "would you like to run",
        "yes, proceed",
        "allow once",
        "allow always",
        "press enter to confirm",
        "enter to select",
        "please explicitly approve:",
    ]

    static let agentMarkers = [
        "? for shortcuts",
        "bypass permissions",
        "accept edits",
        "plan mode on",
        "shift+tab to cycle",
        "esc to interrupt",
        "compacting conversation",
        "esc again to edit previous message",
        "goal paused (/goal resume)",
    ]

    public static func detectAgent(_ paneText: String) -> AgentStatus? {
        let status = classify(paneText)
        if status != .idle { return status }
        let lowered = paneText.lowercased()
        if agentMarkers.contains(where: lowered.contains) { return .idle }
        if lowered.contains(/\d+% (context left|used)/) { return .idle }
        return nil
    }

    public static func classify(_ paneText: String) -> AgentStatus {
        var lines = paneText.split(separator: "\n", omittingEmptySubsequences: false)
        while lines.last?.allSatisfy(\.isWhitespace) == true {
            lines.removeLast()
        }
        let baseTail = lines.suffix(15)
        let tail =
            (baseTail.joined(separator: "\n").lowercased().contains("enter to view")
            ? lines.suffix(40) : baseTail).joined(separator: "\n")
        let lowered = tail.lowercased()
        if lowered.contains(/enter to submit (answer|all)/) { return .waiting }
        if lowered.contains("compacting conversation") || lowered.contains(/esc\b.{0,12}interrupt/) {
            return .busy
        }
        if lowered.contains(/waiting for \d+ background agents? to finish/) {
            return .busy
        }
        if lowered.contains(/\d+ tasks? \(\d+ done, [1-9]\d* in progress, \d+ open\)/) {
            return .busy
        }
        if tail.contains(/\S…\s*\(\d+[hms]/) {
            return .busy
        }
        if waitingMarkers.contains(where: lowered.contains) || hasSelectedOption(tail) {
            return .waiting
        }
        return .idle
    }

    private static func hasSelectedOption(_ tail: String) -> Bool {
        tail.split(separator: "\n").contains {
            $0.trimmingPrefix(while: \.isWhitespace).contains(/^[❯›>]\s*[1-9][.):]\s/)
        }
    }
}

public enum Tmux {
    static let tmux = "PATH=\"$PATH:/opt/homebrew/bin:/usr/local/bin\" tmux"

    public static func listWindowsCommand(session: String) -> String {
        // Without -u, tmux in the C locale substitutes an underscore for the field-separating tab.
        "\(tmux) -u list-windows -t \(shellQuote(session)) -F "
            + "'#{window_index}|#{window_id}|#{window_active}|#{pane_current_command}|#{host}|#{pane_title}\t#{window_name}'"
    }

    public static func listSessionsCommand() -> String {
        "\(tmux) -u list-sessions -F '#{session_name}|#{session_windows}|#{session_attached}|#{session_group}'"
    }

    public static func diagnosticsCommand() -> String {
        let sessions =
            "\(tmux) list-sessions -F 'session|#{session_name}|#{session_windows}|#{session_attached}|#{session_group}'"
        let clients =
            "\(tmux) list-clients -F 'client|#{client_name}|#{session_name}|#{client_pid}|#{client_activity}|#{client_flags}|#{client_written}|#{client_discarded}'"
        let panes =
            "\(tmux) list-panes -a -F 'pane|#{session_name}|#{window_index}|#{window_id}|#{pane_id}|#{pane_pid}|#{pane_current_command}|#{pane_dead}|#{pane_in_mode}|#{pane_input_off}|#{pane_title}'"
        return [sessions, clients, panes].joined(separator: "; ")
    }

    public static func cloneName(session: String, clientTag: String) -> String {
        "\(baseSessionName(session))-psh-\(clientTag)"
    }

    public static func baseSessionName(_ session: String) -> String {
        guard let chain = session.range(of: "(-psh-[0-9a-f]{8})+$", options: .regularExpression) else {
            return session
        }
        return String(session[..<chain.lowerBound])
    }

    public static func currentWindowCommand(clone: String) -> String {
        "\(tmux) display-message -p -t \(shellQuote(clone)) '#{window_index}'"
    }

    public static func parseCurrentWindow(_ output: String) -> Int? {
        Int(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func attachCommand(session: String, windowIndex: Int?, windowID: String? = nil, clientTag: String)
        -> String
    {
        let name = cloneName(session: session, clientTag: clientTag)
        let clone = shellQuote(name)
        let base = formatEscape(session)
        let grouped = "#{S:#{?#{||:#{==:#{session_name},\(base)},#{==:#{session_group},\(base)}},1,}}"
        var parts = [
            "\(tmux) -u \(restoreShellSwap)",
            "if-shell -F \(shellQuote(grouped)) \(shellQuote(swapShell))",
            "new-session -d -t \(shellQuote(session)) -s \(shellQuote(formatLiteral(name)))",
            restoreShellSwap,
        ]
        if let windowID, windowID.count > 1, windowID.hasPrefix("@"), windowID.dropFirst().allSatisfy(\.isNumber) {
            let exists = shellQuote("#{W:#{?#{==:#{window_id},\(windowID)},1,}}")
            let byIndex = windowIndex.map { " " + shellQuote("select-window -t \(clone):\($0)") } ?? ""
            parts.append(
                "if-shell -F -t \(clone) \(exists) \(shellQuote("select-window -t \(windowID)"))\(byIndex)")
        } else if let windowIndex {
            parts.append("select-window -t \(clone):\(windowIndex)")
        }
        parts.append("attach-session -t \(clone)")
        parts.append("set-option -t \(clone) destroy-unattached on")
        parts.append("set-option -t \(clone) status off")
        return parts.joined(separator: " \\; ")
    }

    static let swapShell = [
        "set-option -gF @psh-shell '#{default-shell}'",
        "set-option -gF @psh-command '#{default-command}'",
        "set-option -g @psh-swap 1",
        "set-option -g default-shell /bin/sh",
        "set-option -g default-command true",
    ].joined(separator: " ; ")

    static let restoreShellSwap =
        "if-shell -F '#{@psh-swap}' "
        + shellQuote(
            [
                "set-option -gF default-shell \"#{@psh-shell}\"",
                "set-option -gF default-command \"#{@psh-command}\"",
                "set-option -gu @psh-swap",
                "set-option -gu @psh-shell",
                "set-option -gu @psh-command",
            ].joined(separator: " ; "))

    // tmux expands formats in names and paths, but passes a run of hashes before a style bracket through.
    private static func formatLiteral(_ value: String) -> String {
        value.replacing(/#+\[?/) { match in
            let run = String(match.0)
            return run.hasSuffix("[") ? run : run + run
        }
    }

    static func formatEscape(_ value: String) -> String {
        formatLiteral(value).replacingOccurrences(of: ",", with: "#,").replacingOccurrences(of: "}", with: "#}")
    }

    public static func cleanupClonesCommand() -> String {
        let list =
            "\(tmux) list-sessions -F '#{session_attached}|#{session_created}|#{?session_group,1,}|#{session_name}'"
        let numeric = "case \"$now:$c\" in ''|:*|*:*[!0-9]*|*[!0-9]*:*) false;; *) true;; esac"
        let guards = "[ \"$a\" = 0 ] && [ -n \"$g\" ] && [ -n \"$c\" ] && \(numeric) && [ $((now - c)) -gt 60 ]"
        return "\(tmux) \(restoreShellSwap) 2>/dev/null; s=$(\(list) 2>/dev/null); now=$(date +%s);"
            + " printf '%s\\n' \"$s\" | while IFS='|' read -r a c g n; do"
            + " case \"$n\" in *-psh-????????) \(guards) && \(tmux) kill-session -t \"=$n\";; esac;"
            + " done; true"
    }

    public static func sendKeysCommand(session: String, windowIndex: Int, text: String, pressEnter: Bool) -> String {
        sendKeysCommand(target: "\(session):\(windowIndex)", text: text, pressEnter: pressEnter)
    }

    public static func sendKeysCommand(target: String, text: String, pressEnter: Bool) -> String {
        let quotedTarget = shellQuote(target)
        let send = text.isEmpty ? "" : "\(tmux) send-keys -t \(quotedTarget) -l -- \(shellQuote(text))"
        guard pressEnter else { return send }
        let enter = "\(tmux) send-keys -t \(quotedTarget) Enter"
        return send.isEmpty ? enter : "\(send) \\; send-keys -t \(quotedTarget) Enter"
    }

    public static func paneDirectoryCommand(target: String) -> String {
        "\(tmux) display-message -p -t \(shellQuote(target)) '#{pane_current_path}'"
    }

    public static func leaveCopyModeCommand(target: String) -> String {
        let target = shellQuote(target)
        return "\(tmux) send-keys -t \(target) -X cancel 2>/dev/null; "
            + "[ \"$(\(tmux) display-message -p -t \(target) '#{pane_in_mode}')\" = 0 ]"
    }

    public static func historyTopCommand(target: String) -> String {
        "\(tmux) copy-mode -e -t \(shellQuote(target)) \\; send-keys -t \(shellQuote(target)) -X history-top"
    }

    public static func panePIDCommand(target: String) -> String {
        "\(tmux) display-message -p -t \(shellQuote(target)) '#{pane_pid}'"
    }

    public static func capturePanesCommand(session: String) -> String {
        let target = shellQuote(session)
        return
            "for w in $(\(tmux) list-windows -t \(target) -F '#{window_index}'); do echo \"@@pane:$w@@\"; \(tmux) capture-pane -p -t \(target):$w; done"
    }

    public static func capturePanesDeltaCommand(
        session: String, knownHashes: [Int: String] = [:], tailLines: Int = 40
    ) -> String {
        let target = shellQuote(session)
        let lines = max(1, tailLines)
        let trim =
            "awk 'NF{sub(/[[:space:]]+$/,\"\");last=NR}{a[NR]=$0}END{s=last>\(lines)?last-\(lines - 1):1;for(i=s;i<=last;i++)print a[i]}'"
        let cases = knownHashes.sorted { $0.key < $1.key }.map { index, hash in
            "\(index)) k=\(shellQuote(hash));;"
        }.joined(separator: " ")
        let lookup = cases.isEmpty ? "k=''" : "case \"$w\" in \(cases) *) k='';; esac"
        return
            "for w in $(\(tmux) list-windows -t \(target) -F '#{window_index}'); do "
            + "o=$(\(tmux) capture-pane -p -t \(target):$w | \(trim)); "
            + "h=$(printf '%s' \"$o\" | cksum | awk '{print $1\"-\"$2}'); "
            + "\(lookup); "
            + "if [ -n \"$k\" ] && [ \"$h\" = \"$k\" ]; then printf '@@same:%s@@\\n' \"$w\"; "
            + "else printf '@@pane:%s:%s@@\\n%s\\n' \"$w\" \"$h\" \"$o\"; fi; done"
    }

    public static func paneMetadataCommand(target: String) -> String {
        let target = shellQuote(target)
        return
            "\(tmux) display-message -p -t \(target) '@@meta:#{window_index}|#{window_id}|#{pane_current_command}|#{window_name}@@'"
    }

    public static func batchPaneMetadataCommand(targets: [(id: String, target: String)]) -> String {
        targets.map { item in
            let safeID = item.id.replacingOccurrences(of: "|", with: "_")
            let target = shellQuote(item.target)
            return
                "\(tmux) display-message -p -t \(target) '@@meta:\(safeID)|#{window_index}|#{window_id}|#{pane_current_command}|#{window_name}@@' 2>/dev/null"
        }.joined(separator: "; ") + "; true"
    }

    public static func parsePaneMetadata(_ output: String) -> TmuxPaneMetadata? {
        let line = output.split(separator: "\n", maxSplits: 1).first ?? output[...]
        guard line.hasPrefix("@@meta:"), line.hasSuffix("@@") else { return nil }
        let fields = line.dropFirst(7).dropLast(2).split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count >= 4, let windowIndex = Int(fields[0]), fields[1].hasPrefix("@") else { return nil }
        return TmuxPaneMetadata(
            windowIndex: windowIndex,
            windowName: fields[3...].joined(separator: "|"),
            command: String(fields[2]),
            windowID: String(fields[1])
        )
    }

    public static func parseBatchPaneMetadata(_ output: String) -> [String: TmuxPaneMetadata] {
        var result: [String: TmuxPaneMetadata] = [:]
        for line in output.split(separator: "\n") {
            guard line.hasPrefix("@@meta:"), line.hasSuffix("@@") else { continue }
            let fields = line.dropFirst(7).dropLast(2).split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count >= 5, let windowIndex = Int(fields[1]), fields[2].hasPrefix("@") else { continue }
            result[String(fields[0])] = TmuxPaneMetadata(
                windowIndex: windowIndex,
                windowName: fields[4...].joined(separator: "|"),
                command: String(fields[3]),
                windowID: String(fields[2])
            )
        }
        return result
    }

    public static func capturePaneSnapshotCommand(target: String) -> String {
        let target = shellQuote(target)
        return
            "\(tmux) display-message -p -t \(target) '@@snapshot:#{window_index}|#{window_id}|#{pane_current_command}|#{window_name}@@'"
            + " && \(tmux) capture-pane -p -t \(target)"
    }

    public static func parsePaneSnapshot(_ output: String) -> TmuxPaneSnapshot? {
        let separator = output.firstIndex(of: "\n")
        let header = separator.map { output[..<$0] } ?? output[...]
        guard header.hasPrefix("@@snapshot:"), header.hasSuffix("@@") else { return nil }
        let fields = header.dropFirst(11).dropLast(2).split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count >= 4, let windowIndex = Int(fields[0]), fields[1].hasPrefix("@") else { return nil }
        let text = separator.map { String(output[output.index(after: $0)...]) } ?? ""
        return TmuxPaneSnapshot(
            windowIndex: windowIndex,
            windowName: fields[3...].joined(separator: "|"),
            command: String(fields[2]),
            text: text,
            windowID: String(fields[1])
        )
    }

    public static func isInteractiveShell(_ command: String) -> Bool {
        let name = command.split(separator: "/").last.map(String.init) ?? command
        return ["sh", "bash", "zsh", "fish", "dash", "ash", "ksh", "csh", "tcsh", "nu", "pwsh", "powershell"]
            .contains(name.trimmingCharacters(in: CharacterSet(charactersIn: "-")).lowercased())
    }

    public static func reorderWindowsCommand(session: String, indexes: [Int], fromOffset: Int, toOffset: Int) -> String?
    {
        guard fromOffset >= 0, fromOffset < indexes.count, toOffset >= 0, toOffset <= indexes.count else { return nil }
        let dest = toOffset > fromOffset ? toOffset - 1 : toOffset
        guard dest != fromOffset else { return nil }
        let target = shellQuote(session)
        var swaps: [String] = []
        if dest > fromOffset {
            for position in fromOffset..<dest {
                swaps.append("swap-window -d -s \(target):\(indexes[position]) -t \(target):\(indexes[position + 1])")
            }
        } else {
            for position in stride(from: fromOffset, to: dest, by: -1) {
                swaps.append("swap-window -d -s \(target):\(indexes[position]) -t \(target):\(indexes[position - 1])")
            }
        }
        return "\(tmux) " + swaps.joined(separator: " \\; ")
    }

    public static func orderSessions(_ sessions: [TmuxSession], by saved: [String]) -> [TmuxSession] {
        guard !saved.isEmpty else { return sessions }
        let positions = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return sessions.enumerated()
            .sorted {
                (positions[$0.element.name] ?? saved.count + $0.offset)
                    < (positions[$1.element.name] ?? saved.count + $1.offset)
            }
            .map(\.element)
    }

    public static func parsePaneCaptures(_ output: String) -> [Int: String] {
        parseDeltaPaneCaptures(output, previous: [:]).captures
    }

    public static func parseDeltaPaneCaptures(
        _ output: String, previous: [Int: String], previousHashes: [Int: String] = [:]
    ) -> TmuxDeltaPaneCaptures {
        var captures: [Int: String] = [:]
        var hashes: [Int: String] = [:]
        var current: Int?
        var currentHash: String?
        var lines: [String] = []
        func flush() {
            guard let index = current else { return }
            var text = lines
            while text.last?.isEmpty == true {
                text.removeLast()
            }
            captures[index] = text.joined(separator: "\n")
            if let currentHash { hashes[index] = currentHash }
        }
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@same:"), line.hasSuffix("@@"),
                let index = Int(line.dropFirst(7).dropLast(2))
            {
                flush()
                current = nil
                currentHash = nil
                lines = []
                if let cached = previous[index] {
                    captures[index] = cached
                    if let hash = previousHashes[index] { hashes[index] = hash }
                }
            } else if line.hasPrefix("@@pane:"), line.hasSuffix("@@") {
                let body = line.dropFirst(7).dropLast(2)
                if let colon = body.firstIndex(of: ":"),
                    let index = Int(body[..<colon])
                {
                    flush()
                    current = index
                    let hash = String(body[body.index(after: colon)...])
                    currentHash = hash.isEmpty ? nil : hash
                    lines = []
                } else if let index = Int(body) {
                    flush()
                    current = index
                    currentHash = nil
                    lines = []
                } else if current != nil {
                    lines.append(String(line))
                }
            } else if current != nil {
                lines.append(String(line))
            }
        }
        flush()
        return TmuxDeltaPaneCaptures(captures: captures, hashes: hashes)
    }

    public static func dropStatusLine(_ text: String) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        while lines.last?.allSatisfy(\.isWhitespace) == true { lines.removeLast() }
        guard !lines.isEmpty else { return "" }
        lines.removeLast()
        return lines.joined(separator: "\n")
    }

    public static func previewLines(_ text: String, count: Int) -> String {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in line.contains { $0.isLetter || $0.isNumber } }
            .suffix(count)
            .joined(separator: "\n")
    }

    public static func parseWindows(_ output: String) -> [TmuxWindow] {
        output.split(separator: "\n").compactMap { line in
            if let tab = line.firstIndex(of: "\t") {
                let parts = line[..<tab].split(separator: "|", maxSplits: 5, omittingEmptySubsequences: false)
                guard parts.count == 6, let index = Int(parts[0]), parts[1].hasPrefix("@"), let active = flag(parts[2])
                else { return nil }
                let command = String(parts[3])
                return TmuxWindow(
                    index: index, name: String(line[line.index(after: tab)...]), active: active,
                    windowID: String(parts[1]), command: command,
                    title: sessionTitle(paneTitle: String(parts[5]), command: command, host: String(parts[4])))
            }
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 4,
                let index = Int(parts[0]),
                parts[1].hasPrefix("@"),
                let active = flag(parts[2])
            else { return nil }
            let name = parts[3...].joined(separator: "|")
            return TmuxWindow(index: index, name: name, active: active, windowID: String(parts[1]))
        }
    }

    public static func sessionTitle(paneTitle: String, command: String, host: String, cwd: String? = nil) -> String? {
        guard !isInteractiveShell(command) else { return nil }
        guard let title = SessionTitle.clean(paneTitle, host: host, cwd: cwd), !isPlaceholderWindowName(title),
            title != command
        else { return nil }
        return title
    }

    public static func isPlaceholderWindowName(_ name: String) -> Bool {
        name.isEmpty || name == "[tmux]" || name == "[dead]" || name == "[tmux][dead]"
    }

    public static func liveWindowName(terminalTitle: String?, windowName: String, agentRunning: Bool) -> String {
        guard agentRunning, let title = SessionTitle.clean(terminalTitle), !isPlaceholderWindowName(title) else {
            return windowName
        }
        return title
    }

    public static func windowDisplayName(window: TmuxWindow, session: String, records: [TabRecord]) -> String {
        let record = records.first { $0.tmuxSession == session && $0.windowIndex == window.index }
        if let name = record?.name, !name.isEmpty { return name }
        if let title = window.title { return title }
        if let name = record?.windowName, !isPlaceholderWindowName(name) { return name }
        if !isPlaceholderWindowName(window.name) { return window.name }
        return "window \(window.index)"
    }

    public static func parseSessions(_ output: String) -> [TmuxSession] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 4,
                let windows = Int(parts[parts.count - 3]),
                let attachedClients = Int(parts[parts.count - 2])
            else { return nil }
            let name = parts[0..<(parts.count - 3)].joined(separator: "|")
            let group = parts.last!.isEmpty ? nil : String(parts.last!)
            return TmuxSession(name: name, windows: windows, attached: attachedClients > 0, group: group)
        }
    }

    public static func consolidateGroups(_ sessions: [TmuxSession]) -> [TmuxSession] {
        var order: [String] = []
        var merged: [String: TmuxSession] = [:]
        for session in sessions {
            let base = baseSessionName(session.name)
            let baseSession = sessions.first { $0.name == base }
            let key = baseSession.map { $0.group ?? $0.name } ?? session.group ?? session.name
            if var existing = merged[key] {
                existing.attached = existing.attached || session.attached
                if session.name == key
                    || (isPocketShellClone(existing.name) && !isPocketShellClone(session.name))
                {
                    existing.name = session.name
                    existing.windows = session.windows
                }
                merged[key] = existing
            } else {
                order.append(key)
                merged[key] = session
            }
        }
        return order.compactMap { merged[$0] }
    }

    public static func canonicalSessionNames(_ output: String, requested: [String]) -> [String] {
        let sessionMap = canonicalSessionMap(output, requested: requested)
        let names = requested.compactMap { sessionMap[$0] }
        return names.isEmpty
            ? requested
            : names.reduce(into: []) {
                if !$0.contains($1) { $0.append($1) }
            }
    }

    public static func canonicalSessionMap(_ output: String, requested: [String]) -> [String: String] {
        let parsed = parseSessions(output)
        let canonical = consolidateGroups(parsed)
        return requested.reduce(into: [:]) { result, requestedName in
            let base = baseSessionName(requestedName)
            let alias = parsed.contains { $0.name == base } ? base : requestedName
            let requestedGroup = parsed.first { $0.name == alias }.map { $0.group ?? $0.name }
            if let session = canonical.first(where: { session in
                session.name == alias || session.group == alias
                    || requestedGroup.map { (session.group ?? session.name) == $0 } == true
            }) {
                result[requestedName] = session.name
            }
        }
    }

    private static func isPocketShellClone(_ name: String) -> Bool {
        name.contains(/-psh-[[:alnum:]]+$/)
    }

    public static func normalizedSessionName(_ name: String) -> String {
        name.replacing(/[.:]/, with: "_")
    }

    public static func newSessionCommand(name: String, directory: String? = nil) -> String {
        let command = "\(tmux) new-session -d -s \(shellQuote(formatLiteral(name)))"
        guard let directory else { return command }
        return inDirectory(directory, command: command)
    }

    public static func directorySession(_ path: String) -> (name: String, command: String) {
        let name = normalizedSessionName((path as NSString).lastPathComponent)
        let create = newSessionCommand(name: name, directory: path)
        return (name, "\(create) || \(tmux) has-session -t \(shellQuote("=" + name))")
    }

    private static func inDirectory(_ path: String, command: String) -> String {
        func quote(_ path: String) -> String {
            if path == "~" { return "\"$HOME\"" }
            if path.hasPrefix("~/") { return "\"$HOME\"" + shellQuote(String(path.dropFirst())) }
            return shellQuote(path)
        }
        // tmux silently falls back to the home directory if it cannot enter -c.
        let folder = quote(path)
        let start = quote(formatLiteral(path))
        return "[ -d \(folder) ] && [ -x \(folder) ] && \(command) -c \(start)"
    }

    public static func newWindowCommand(session: String) -> String {
        "\(tmux) new-window -t \(shellQuote("=" + session)):"
    }

    public static func newWindowCommand(session: String, directory: String) -> String {
        let exists = "\(tmux) has-session -t \(shellQuote("=" + session))"
        let window = inDirectory(directory, command: newWindowCommand(session: session))
        let create = newSessionCommand(name: session, directory: directory)
        let metadata = " -P -F '#{window_index}|#{window_id}|#{window_active}|#{window_name}'"
        return "if \(exists) 2>/dev/null; then \(window)\(metadata); else \(create)\(metadata); fi"
    }

    public static func renameWindowCommand(session: String, windowIndex: Int, name: String) -> String {
        "\(tmux) rename-window -t \(shellQuote(session)):\(windowIndex) \(shellQuote(name))"
    }

    public static func renameSessionCommand(from oldName: String, to newName: String) -> String {
        "\(tmux) rename-session -t \(shellQuote(oldName)) \(shellQuote(formatLiteral(newName)))"
    }

    public static func killSessionCommand(name: String) -> String {
        "\(tmux) kill-session -t \(shellQuote(name))"
    }

    public static func killWindowCommand(session: String, windowIndex: Int) -> String {
        "\(tmux) kill-window -t \(shellQuote(session)):\(windowIndex)"
    }

    public static let nextPaneKeys = "\u{02}o"
    public static let zoomPaneKeys = "\u{02}z"
    public static let nextWindowKeys = "\u{02}n"
    public static let previousWindowKeys = "\u{02}p"
    public static let newWindowKeys = "\u{02}c"
    public static let splitHorizontalKeys = "\u{02}%"
    public static let splitVerticalKeys = "\u{02}\""

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func flag(_ value: Substring) -> Bool? {
        switch value {
        case "0": false
        case "1": true
        default: nil
        }
    }
}
