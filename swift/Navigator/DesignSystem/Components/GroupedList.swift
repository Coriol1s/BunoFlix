import SwiftUI

/// The iOS grouped list, as Settings draws it, in Navigator's palette and
/// type. Build the screen as a `Form` of `Section`s and apply
/// `.groupedList()` to the form and `.groupedRows()` to each section:
///
///     Form {
///         Section {
///             Toggle("Haptic feedback", isOn: $value)
///         } header: {
///             ListHeader("General")
///         } footer: {
///             ListFooter("Plays a light tap when you press a button.")
///         }
///         .groupedRows()
///     }
///     .groupedList()
///
/// Rows keep the system's height, separators, disclosure indicators, press
/// highlight and focus behavior. Use `NavigationLink(value: RoutePush(...))`
/// for a row that opens another page, so it gets the system chevron.
extension View {
    /// The grouped form style with Navigator's background, type and tint.
    func groupedList() -> some View {
        formStyle(.grouped)
            #if os(iOS)
            .scrollContentBackground(.hidden)
            #endif
            .modifier(ReadableListWidth())
            .background(Palette.groupedBackground)
            .font(TypeRole.row.font)
            .tint(Palette.primary)
    }

    /// Raised row backgrounds for one section.
    func groupedRows() -> some View {
        listRowBackground(Palette.groupedRow)
    }
}

/// Keeps grouped rows in a 680-point column on wide windows (iPad, a
/// landscape Max), so labels and their values stay close together. Narrower
/// windows keep the system's own margins.
private struct ReadableListWidth: ViewModifier {
    static let maxWidth: CGFloat = 680
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        let inset = (width - Self.maxWidth) / 2
        // nil keeps the system margin. a zero margin pushes the inset
        // grouped rows to the screen edges and squares their corners.
        content
            .contentMargins(.horizontal, inset > 0 ? inset : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// A section header in sentence case: muted 13-point text, as iOS draws it.
struct ListHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(TypeRole.listNote.face(.medium).font)
            .foregroundStyle(Palette.mutedForeground)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section footer: muted 13-point text that explains the rows above.
struct ListFooter: View {
    let text: String
    var isError = false

    init(_ text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    var body: some View {
        Text(text)
            .font(TypeRole.listNote.font)
            .foregroundStyle(isError ? Palette.destructive : Palette.mutedForeground)
    }
}

/// A row with a label and a second muted line, such as a name and its
/// version. Truncates both lines rather than wrapping.
struct SubtitleRow: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .foregroundStyle(Palette.foreground)
            Text(subtitle)
                .font(TypeRole.rowDetail.font)
                .foregroundStyle(Palette.mutedForeground)
        }
        .lineLimit(1)
        .padding(.vertical, 2)
    }
}
