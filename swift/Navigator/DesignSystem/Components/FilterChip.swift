import SwiftUI

/// A filter toggle (`stream-filter-chip.tsx`): a 48-point capsule whose
/// check slot opens to 22 points as it turns on, so the row reflows like
/// the web filter. Selected chips invert to the action glass. The stream
/// filters and the library filters both use it.
///
/// Each part keeps its own timing, as on mobile: the slot opens on a
/// 0.35-second spring, the check fades in 200 ms (out in 150 ms, before the
/// label slides back over it) and the glass color cross-fades in 250 ms.
struct FilterChip<Content: View>: View {
    let selected: Bool
    let accessibilityLabel: String
    let identifier: String
    let toggle: () -> Void
    /// The chip's label, drawn in the ink it is given.
    @ViewBuilder let label: (Color) -> Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(HapticsService.self) private var haptics

    private static var slot: Animation { .spring(duration: 0.35, bounce: 0) }
    private static var color: Animation { .easeInOut(duration: 0.25) }

    var body: some View {
        let action = Palette.Action.colors(for: colorScheme)
        let ink = selected ? action.label : Palette.foreground
        Button {
            haptics.play(.selection)
            withAnimation(reduceMotion ? nil : Self.slot) { toggle() }
        } label: {
            HStack(spacing: 0) {
                LucideIcon(.check, size: 16, strokeWidth: 2.5)
                    .foregroundStyle(ink)
                    .opacity(selected ? 1 : 0)
                    .offset(x: selected || reduceMotion ? 0 : -4)
                    .animation(reduceMotion ? nil : .easeOut(duration: selected ? 0.2 : 0.15), value: selected)
                    .frame(width: selected ? 22 : 0, alignment: .leading)
                    .clipped()
                label(ink)
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
            .frame(minWidth: ControlMetrics.minHeight, minHeight: ControlMetrics.minHeight)
            .contentShape(Capsule())
            // The label and slot keep the spring; only the glass takes the
            // slower color fade.
            .animation(reduceMotion ? nil : Self.slot, value: selected)
            .glassSurface(
                in: Capsule(),
                tint: selected ? action.fill : nil,
                interactive: true,
                appearance: selected ? action.glassScheme : nil,
                fallback: .fill(selected ? action.fill : Palette.muted)
            )
            .animation(reduceMotion ? nil : Self.color, value: selected)
        }
        .cardButton(pressScale: !usesLiquidGlass)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(identifier)
    }
}

extension FilterChip where Content == FilterChipText {
    /// A chip with a plain text label.
    init(_ title: String, selected: Bool, identifier: String, toggle: @escaping () -> Void) {
        self.init(selected: selected, accessibilityLabel: title, identifier: identifier, toggle: toggle) { ink in
            FilterChipText(title: title, ink: ink)
        }
    }
}

/// A filter chip's text label.
struct FilterChipText: View {
    let title: String
    let ink: Color

    var body: some View {
        Text(title)
            .navigatorFont(TypeRole.control.face(.semibold))
            .foregroundStyle(ink)
            .lineLimit(1)
    }
}
