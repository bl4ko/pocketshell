import Foundation

public enum WorkspaceSync {
    public enum Action: Equatable, Sendable {
        case push
        case apply(HostWorkspace)
        case none
    }

    public enum DeltaRead: Equatable, Sendable {
        case unchanged
        case missing
        case updated(HostWorkspace, hash: String?)
    }

    public static let readCommand = "cat \"$HOME/.config/pocketshell/workspace.json\" 2>/dev/null"

    public static func deltaReadCommand(lastHash: String?) -> String {
        let path = "$HOME/.config/pocketshell/workspace.json"
        let expected = lastHash.map { "'\($0.replacingOccurrences(of: "'", with: "'\\''"))'" } ?? "''"
        return
            "p=\"\(path)\"; [ -f \"$p\" ] || { printf '@@missing@@\\n'; exit 0; }; "
            + "h=$(cksum < \"$p\" | awk '{print $1\"-\"$2}'); "
            + "if [ -n \(expected) ] && [ \"$h\" = \(expected) ]; then printf '@@same@@\\n'; "
            + "else printf '@@hash:%s@@\\n' \"$h\"; cat \"$p\"; fi"
    }

    public static func parseDeltaRead(_ output: String) -> DeltaRead {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "@@same@@" { return .unchanged }
        if trimmed == "@@missing@@" || trimmed.isEmpty { return .missing }
        if output.hasPrefix("@@hash:"), let newline = output.firstIndex(of: "\n") {
            let header = output[..<newline]
            if header.hasSuffix("@@") {
                let hash = String(header.dropFirst(7).dropLast(2))
                let body = String(output[output.index(after: newline)...])
                if let workspace = decode(body) {
                    return .updated(workspace, hash: hash.isEmpty ? nil : hash)
                }
                return .missing
            }
        }
        if let workspace = decode(output) { return .updated(workspace, hash: nil) }
        return .missing
    }

    public static func writeCommand(_ workspace: HostWorkspace, replacing remote: HostWorkspace? = nil) -> String? {
        guard let data = try? JSONEncoder().encode(workspace) else { return nil }
        let payload = data.base64EncodedString()
        let path = "$HOME/.config/pocketshell/workspace.json"
        let temporaryPath = "\(path).\(UUID().uuidString).tmp"
        var command =
            "mkdir -p \"$HOME/.config/pocketshell\" && printf '%s' '\(payload)'"
            + " | base64 -d > \"\(temporaryPath)\""
        if let remote {
            let stamp = Int(remote.updatedAt.timeIntervalSince1970 * 1_000)
            command +=
                " && { [ ! -f \"\(path)\" ] || cp \"\(path)\" \"\(path).bak-\(stamp)\"; }"
                + " && { ls -1t \"\(path).bak-\"* 2>/dev/null | awk 'NR>5' | xargs rm -f 2>/dev/null; true; }"
        }
        return command + " && mv \"\(temporaryPath)\" \"\(path)\""
    }

    public static func decode(_ output: String) -> HostWorkspace? {
        guard let data = output.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HostWorkspace.self, from: data)
    }

    public static func action(localUpdatedAt: Date?, remote: HostWorkspace?) -> Action {
        switch (localUpdatedAt, remote) {
        case (nil, nil):
            return .none
        case (nil, let remote?):
            return .apply(remote)
        case (.some, nil):
            return .push
        case let (local?, remote?):
            if remote.updatedAt > local { return .apply(remote) }
            if remote.updatedAt < local { return .push }
            return .none
        }
    }
}
