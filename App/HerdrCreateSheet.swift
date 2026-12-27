import HerdrKit
import SwiftUI

struct HerdrCreateSheet: View {
    private enum Field { case branch, name, folder }

    @AppStorage(AppSettings.herdrAgentKindKey) private var agentKind = ""
    @FocusState private var focus: Field?
    @State private var workspace: HerdrOutline.Workspace?
    @State private var label = ""
    @State private var branch = ""
    @State private var folder: String?

    let controller: ConnectionController
    let request: HerdrCreateRequest
    let outline: HerdrOutline?
    let onCreated: () -> Void

    private var directory: String {
        if let folder { return folder }
        if let workspace { return workspace.workingDirectory ?? "" }
        return request.cwd ?? ""
    }

    private var creation: HerdrCreation {
        HerdrCreation(
            item: workspace.map { .tab(workspaceID: $0.id) } ?? request.item,
            label: label, cwd: directory, branch: branch, agentKind: agentKind.isEmpty ? nil : agentKind)
    }

    var body: some View {
        SessionCreationForm(title: title, identifier: "herdr-create", canCreate: creation.canCreate, create: create) {
            Section {
                destination
                if request.item.isWorktree {
                    LabeledContent("Branch") {
                        TextField("Branch", text: $branch, prompt: .hint("Required"))
                            .focused($focus, equals: .branch)
                            .submitLabel(.next)
                            .onSubmit { focus = .name }
                            .accessibilityIdentifier("herdr-create-branch")
                    }
                }
                let nameTitle = request.item.isSplit ? "Pane name" : "Name"
                LabeledContent(nameTitle) {
                    TextField(nameTitle, text: $label, prompt: .hint("Optional"))
                        .focused($focus, equals: .name)
                        .accessibilityIdentifier("herdr-create-name")
                }
            }
            .listRowBackground(PocketshellTheme.surface)
            Section {
                if !request.item.isWorktree { folderField }
                Picker("Start", selection: $agentKind) {
                    Text("Shell").tag("")
                    ForEach(Herdr.agentKinds, id: \.self) { kind in
                        Text(kind).tag(kind)
                    }
                }
                .accessibilityIdentifier("herdr-create-agent")
            }
            .listRowBackground(PocketshellTheme.surface)
        }
        .onAppear { focus = request.item.isWorktree ? .branch : .name }
    }

    @ViewBuilder private var destination: some View {
        switch request.item {
        case .tab(let workspaceID):
            if let outline, outline.workspaces.count > 1 {
                Picker(
                    "Workspace",
                    selection: Binding(
                        get: { workspace?.id ?? workspaceID },
                        set: { id in workspace = outline.workspaces.first { $0.id == id } }
                    )
                ) {
                    ForEach(outline.workspaces) { item in
                        Text(item.label).tag(item.id)
                    }
                }
                .accessibilityIdentifier("herdr-create-workspace")
            } else {
                LabeledContent("Workspace", value: request.place)
            }
        case .workspace: LabeledContent("Host", value: request.place)
        case .worktree: LabeledContent("Workspace", value: request.place)
        case .split: LabeledContent("Pane", value: request.place)
        }
    }

    private var folderField: some View {
        HStack {
            Text("Folder")
            TextField(
                "Folder", text: Binding(get: { directory }, set: { folder = $0 }), prompt: .hint("Herdr default")
            )
            .focused($focus, equals: .folder)
            .accessibilityIdentifier("herdr-create-folder")
            Menu {
                Button("Herdr default") { folder = "" }
                    .accessibilityIdentifier("herdr-folder-default")
                ForEach(outline?.workingDirectories ?? [], id: \.self) { path in
                    Button(path) { folder = path }
                        .accessibilityIdentifier("herdr-folder-\(path)")
                }
            } label: {
                Image(systemName: "folder")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Choose a folder from open panes")
            .accessibilityIdentifier("herdr-create-folders")
        }
    }

    private var title: String {
        switch request.item {
        case .tab: "New Tab"
        case .split(_, .right): "Split Right"
        case .split(_, .down): "Split Down"
        case .workspace: "New Workspace"
        case .worktree: "New Worktree"
        }
    }

    private func create() async -> String? {
        focus = nil
        return await controller.createInHerdr(creation, onCreated: onCreated)
    }
}
