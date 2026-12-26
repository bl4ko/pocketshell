import SwiftUI

struct HostChoiceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    let name: String
    let textSize: DynamicTypeSize
    let openHerdr: () -> Void
    let openShells: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    title
                    choice("Herdr", action: openHerdr)
                    choice("Shells & tmux", action: openShells)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .dynamicTypeSize(textSize)
            }
            .scrollIndicatorsFlash(onAppear: true)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .paperScreen()
        }
    }

    private var title: some View {
        ViewThatFits(in: .horizontal) {
            Text("Open \(name)")
            Text("Open\n\(name)")
            Text("Open\n\(name)").font(.caption2.bold())
            Text("Open \(name)").font(.caption2.bold()).lineLimit(verticalSizeClass == .compact ? 2 : 5)
        }
        .font(.headline)
        .foregroundStyle(PocketshellTheme.ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Open \(name)")
        .accessibilityAddTraits(.isHeader)
    }

    private func choice(_ label: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            Text(label)
                .font(.body.weight(.semibold))
                .foregroundStyle(PocketshellTheme.accent)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(PocketshellTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(PocketshellTheme.border))
        }
        .buttonStyle(.plain)
    }
}
