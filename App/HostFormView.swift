import Models
import SwiftUI

struct HostFormView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let host: HostConfig?
    @State private var name = ""
    @State private var hostname = ""
    @State private var alternateHostnames = ""
    @State private var port = 22
    @State private var username = ""
    @State private var group = ""
    @State private var keyTag = AppStore.deviceKeyTag
    @State private var tmuxSession = ""
    @State private var onConnectCommand = ""
    @State private var proxyJump: UUID?
    @State private var hostKeyFingerprint: String?
    @AppStorage(AppSettings.iCloudCredentialsSyncKey) private var credentialsSync = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    FormRow("Name") {
                        TextField("Name", text: $name, prompt: .hint("Required"))
                    }
                    HostnameField(hostname: $hostname)
                    FormRow("Alternate hostnames", stacked: true) {
                        TextField(
                            "Alternate hostnames", text: $alternateHostnames,
                            prompt: .hint("Optional hostnames or IPs"), axis: .vertical
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }
                    FormRow("Port") {
                        TextField("Port", value: $port, format: .number.grouping(.never), prompt: .hint("Required"))
                            .keyboardType(.numberPad)
                    }
                    FormRow("Username") {
                        TextField("Username", text: $username, prompt: .hint("Required"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    GroupField(group: $group, groups: groups)
                    Picker("Key", selection: $keyTag) {
                        Text(credentialsSync ? "Shared PocketShell key" : "Device key").tag(AppStore.deviceKeyTag)
                        ForEach(store.importedKeys) { key in
                            Text(key.name).tag(key.tag)
                        }
                    }
                    Picker("Jump host", selection: $proxyJump) {
                        Text("Direct").tag(UUID?.none)
                        ForEach(bastionCandidates) { candidate in
                            Text(candidate.name).tag(UUID?.some(candidate.id))
                        }
                    }
                    .accessibilityIdentifier("jump-host-picker")
                }
                Section {
                    FormRow("tmux session") {
                        TextField("tmux session", text: $tmuxSession, prompt: .hint("Optional"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    FormRow("On-connect command", stacked: true) {
                        TextField("On-connect command", text: $onConnectCommand, prompt: .hint("Optional"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } footer: {
                    Text(
                        "Running Herdr sessions are discovered automatically. With a tmux session set, connecting also lists its windows."
                    )
                }
                if let host, let fingerprint = hostKeyFingerprint {
                    Section("SSH Host Key") {
                        Text(fingerprint)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button("Forget Host Key", role: .destructive) {
                            try? store.knownHosts.revoke(hostID: host.id, hostnames: host.hostnames, port: host.port)
                            hostKeyFingerprint = nil
                            store.saveConfigToCloud()
                        }
                        .accessibilityIdentifier("host.forgetHostKey")
                    }
                }
            }
            .navigationTitle(host == nil ? "New SSH Host" : "Edit SSH Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.isEmpty || hostname.isEmpty || username.isEmpty)
                }
            }
            .onAppear {
                guard let host else { return }
                name = host.name
                hostname = host.hostname
                alternateHostnames = (host.alternateHostnames ?? []).joined(separator: ", ")
                port = host.port
                username = host.username
                group = host.group ?? ""
                keyTag = host.keyTag
                tmuxSession = host.tmuxSession ?? ""
                onConnectCommand = host.onConnectCommand ?? ""
                proxyJump = host.proxyJump
                hostKeyFingerprint = try? store.knownHosts.fingerprint(
                    hostID: host.id, hostnames: host.hostnames, port: host.port)
            }
            .themedScreen()
        }
    }

    private func save() {
        var updated = host ?? HostConfig(name: "", hostname: "", username: "", keyTag: AppStore.deviceKeyTag)
        updated.name = name
        updated.hostname = hostname
        let alternates =
            alternateHostnames
            .split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != hostname }
        let uniqueAlternates = alternates.reduce(into: [String]()) { result, value in
            if !result.contains(value) { result.append(value) }
        }
        updated.alternateHostnames = uniqueAlternates.isEmpty ? nil : uniqueAlternates
        updated.port = port
        updated.username = username
        updated.group =
            group.trimmingCharacters(in: .whitespaces).isEmpty
            ? nil
            : group.trimmingCharacters(in: .whitespaces)
        updated.keyTag = keyTag
        updated.tmuxSession = tmuxSession.isEmpty ? nil : tmuxSession
        updated.onConnectCommand = onConnectCommand.isEmpty ? nil : onConnectCommand
        updated.proxyJump = proxyJump
        if let index = store.hosts.firstIndex(where: { $0.id == updated.id }) {
            store.hosts[index] = updated
        } else {
            store.hosts.append(updated)
        }
        dismiss()
    }

    private var bastionCandidates: [HostConfig] {
        store.hosts.filter { $0.id != host?.id }
    }

    private var groups: [String] {
        Array(Set(store.hosts.compactMap(\.group) + store.vncHosts.compactMap(\.group))).sorted()
    }
}

struct GroupField: View {
    @Binding var group: String
    let groups: [String]

    var body: some View {
        HStack {
            FormRow("Group") {
                TextField("Group", text: $group, prompt: .hint("Optional"))
                    .autocorrectionDisabled()
            }
            Menu {
                Button("No group") { group = "" }
                ForEach(groups, id: \.self) { name in
                    Button(name) { group = name }
                }
            } label: {
                Image(systemName: "chevron.up.chevron.down")
            }
            .accessibilityLabel("Choose group")
            .accessibilityIdentifier("group-picker")
        }
    }
}
