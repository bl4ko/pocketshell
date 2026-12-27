import SwiftUI
import TmuxKit

struct SessionCreationForm<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var failure: String?

    let title: String
    let identifier: String
    let canCreate: Bool
    let create: () async -> String?
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        NavigationStack {
            Form(content: fields)
                .font(PocketshellTheme.mono(14))
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .scrollDismissesKeyboard(.interactively)
                .disabled(working)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(working)
                            .accessibilityIdentifier("\(identifier)-cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if working {
                            ProgressView().accessibilityLabel("Creating")
                        } else {
                            Button("Create", action: submit)
                                .disabled(!canCreate)
                                .accessibilityIdentifier("\(identifier)-confirm")
                        }
                    }
                }
                .alert(
                    "Could not create",
                    isPresented: Binding(
                        get: { failure != nil }, set: { if !$0 { failure = nil } }
                    )
                ) {
                    Button("OK") {}
                } message: {
                    Text(failure ?? "").accessibilityIdentifier("\(identifier)-error")
                }
                .paperScreen()
        }
        .interactiveDismissDisabled(working)
    }

    private func submit() {
        guard !working, canCreate else { return }
        working = true
        Task {
            if let message = await create() {
                working = false
                failure = message
            }
        }
    }
}

private struct FormNote: View {
    let text: String
    var isError = false

    var body: some View {
        Text(text)
            .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.foreground))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TmuxCreateSheet: View {
    @State private var name = ""
    @State private var folder = ""
    @FocusState private var naming: Bool

    @ObservedObject var controller: ConnectionController
    let hostName: String
    let sessions: [TmuxSession]
    let onCreated: (String) -> Void

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sessionName: String { Tmux.normalizedSessionName(trimmed) }
    private var duplicate: Bool { sessions.contains { $0.name == sessionName } }

    var body: some View {
        SessionCreationForm(
            title: "New tmux session", identifier: "tmux-create",
            canCreate: controller.phase.canListSessions && !trimmed.isEmpty && !duplicate,
            create: create
        ) {
            Section {
                LabeledContent("Host", value: hostName)
                LabeledContent("Name") {
                    TextField("Name", text: $name, prompt: .hint("Required"))
                        .focused($naming)
                        .accessibilityIdentifier("tmux-create-name")
                }
                LabeledContent("Folder") {
                    TextField("Folder", text: $folder, prompt: .hint("Default"))
                        .accessibilityIdentifier("tmux-create-folder")
                }
            } footer: {
                if duplicate {
                    FormNote(text: "A session named “\(sessionName)” already exists.", isError: true)
                        .accessibilityIdentifier("tmux-create-duplicate")
                } else if sessionName != trimmed {
                    FormNote(text: "tmux will use “\(sessionName)”.")
                        .accessibilityIdentifier("tmux-create-normalized")
                }
            }
            .listRowBackground(PocketshellTheme.surface)
            SessionConnectionNotice(phase: controller.phase)
                .multilineTextAlignment(.leading)
        }
        .onAppear { naming = true }
    }

    private func create() async -> String? {
        naming = false
        let session = sessionName
        let directory = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await controller.createTmuxSession(named: session, directory: directory.isEmpty ? nil : directory)
            onCreated(session)
            return nil
        } catch {
            return "Could not create \(session). Check the session name, folder and connection."
        }
    }
}
