import Models
import SwiftUI

struct VNCHostFormView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var hostname: String
    @State private var port: String
    @State private var username: String
    @State private var password = ""
    @State private var group: String

    private let existing: VNCHostConfig?

    init(host: VNCHostConfig?) {
        existing = host
        _name = State(initialValue: host?.name ?? "")
        _hostname = State(initialValue: host?.hostname ?? "")
        _port = State(initialValue: String(host?.port ?? 5900))
        _username = State(initialValue: host?.username ?? "")
        _group = State(initialValue: host?.group ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    FormRow("Name") {
                        TextField("Name", text: $name, prompt: .hint("Required"))
                    }
                    HostnameField(hostname: $hostname)
                    FormRow("Port") {
                        TextField("Port", text: $port, prompt: .hint("5900"))
                            .keyboardType(.numberPad)
                    }
                    GroupField(group: $group, groups: groups)
                }
                Section {
                    FormRow("Username") {
                        TextField("Username", text: $username, prompt: .hint("Optional"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    FormRow("Password") {
                        SecureField(
                            "Password", text: $password,
                            prompt: .hint(existing == nil ? "Optional" : "Unchanged if empty"))
                    }
                } footer: {
                    Text(
                        "For macOS Screen Sharing use your macOS login. Leave username empty for plain VNC password auth."
                    )
                }
            }
            .navigationTitle(existing == nil ? "New VNC Desktop" : "Edit VNC Desktop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.isEmpty || hostname.isEmpty)
                }
            }
            .themedScreen()
        }
    }

    private func save() {
        var host = existing ?? VNCHostConfig(name: name, hostname: hostname)
        host.name = name
        host.hostname = hostname
        host.port = Int(port) ?? 5900
        host.username = username
        host.group = group.isEmpty ? nil : group
        if let index = store.vncHosts.firstIndex(where: { $0.id == host.id }) {
            store.vncHosts[index] = host
        } else {
            store.vncHosts.append(host)
        }
        if !password.isEmpty {
            store.setVNCPassword(password, for: host)
        }
        dismiss()
    }

    private var groups: [String] {
        Array(Set(store.hosts.compactMap(\.group) + store.vncHosts.compactMap(\.group))).sorted()
    }
}
