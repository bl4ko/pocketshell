import Models
import SwiftUI

extension Text {
    static func hint(_ text: String) -> Text {
        Text(text).foregroundStyle(PocketshellTheme.formHint)
    }

    static func hint(_ text: String, themeName: String) -> Text {
        Text(text).foregroundStyle(Color(hexRGB: FormPalette(theme: .named(themeName)).hint))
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

private struct SteadyFieldHeight: ViewModifier {
    @ScaledMetric private var height: CGFloat = 23

    func body(content: Content) -> some View {
        content.frame(minHeight: height)
    }
}

extension View {
    func steadyFieldHeight() -> some View {
        modifier(SteadyFieldHeight())
    }
}

private struct PageNote: ViewModifier {
    @AppStorage(AppSettings.terminalThemeKey) private var themeName = TerminalTheme.defaultTheme.name

    func body(content: Content) -> some View {
        content.foregroundStyle(Color(hexRGB: FormPalette(theme: .named(themeName)).note))
    }
}

extension View {
    func pageNote() -> some View {
        modifier(PageNote())
    }
}

struct HostnameField: View {
    @Binding var hostname: String
    @FocusState private var focused: Bool

    var body: some View {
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
