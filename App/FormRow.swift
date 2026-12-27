import SwiftUI

extension Text {
    static func hint(_ text: String) -> Text {
        Text(text).foregroundStyle(PocketshellTheme.formHint)
    }
}

struct FormRow<Field: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let stacked: Bool
    let alignment: VerticalAlignment
    let field: Field

    init(
        _ title: String, stacked: Bool = false, alignment: VerticalAlignment = .firstTextBaseline,
        @ViewBuilder field: () -> Field
    ) {
        self.title = title
        self.stacked = stacked
        self.alignment = alignment
        self.field = field()
    }

    var body: some View {
        let stacks = stacked || dynamicTypeSize.isAccessibilitySize
        let layout =
            stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: 12))
        layout {
            Text(title)
                .layoutPriority(1)
            field
                .multilineTextAlignment(stacks ? .leading : .trailing)
                .accessibilityLabel(title)
        }
    }
}

struct HostnameField: View {
    @Binding var hostname: String
    @FocusState private var focused: Bool

    var body: some View {
        // An empty vertical-axis TextField reports its top as the first baseline, which makes the row taller.
        FormRow("Hostname", alignment: .top) {
            TextField("Hostname", text: $hostname, prompt: .hint("Hostname or IP"), axis: .vertical)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .onChange(of: hostname) { _, value in
                    guard value.contains(where: \.isNewline) else { return }
                    hostname = value.filter { !$0.isNewline }
                    focused = false
                }
        }
    }
}
