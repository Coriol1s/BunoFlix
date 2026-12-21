import NavigatorKit
import SwiftUI

// parity: streams.filters
/// The quality filter pane: one group per kind of fact the versions carry,
/// then "Show N streams" and Clear (`stream-results-screen.tsx`).
struct StreamFilterPane: View {
    let groups: [StreamFilterGroup]
    @Binding var selected: Set<String>
    let resultCount: Int
    let contentWidth: CGFloat
    let showsHeading: Bool
    /// The actions sit at the foot of this height when the groups are short.
    var minHeight: CGFloat = 0
    let apply: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            if showsHeading {
                Text("Filters")
                    .navigatorFont(.railTitle)
                    .foregroundStyle(Palette.foreground)
                    .accessibilityAddTraits(.isHeader)
            }
            if groups.isEmpty {
                Text("No quality filters available for these streams.")
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
            }
            ForEach(groups, id: \.label) { group in
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text(group.label)
                        .navigatorFont(TypeRole.bodyMedium.face(.semibold))
                        .foregroundStyle(Palette.foreground)
                        .accessibilityAddTraits(.isHeader)
                    FlowLayout(spacing: Spacing.s) {
                        ForEach(group.options) { option in
                            StreamFilterChip(option: option, selected: selected.contains(option.id)) {
                                if selected.contains(option.id) { selected.remove(option.id) } else { selected.insert(option.id) }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            StreamFilterActions(
                count: resultCount,
                active: !selected.isEmpty,
                contentWidth: contentWidth,
                fontScale: TypeRole.body.fontScale(at: dynamicTypeSize),
                apply: apply,
                clear: { selected = [] }
            )
            .padding(.top, Spacing.xs)
        }
        .frame(minHeight: max(0, minHeight), alignment: .top)
    }
}

/// A quality toggle: the shared filter chip, with the format's logo in
/// place of its name where there is one.
struct StreamFilterChip: View {
    let option: StreamFilterGroup.Option
    let selected: Bool
    let toggle: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        FilterChip(selected: selected, accessibilityLabel: option.label, identifier: "stream-filter-\(option.id)", toggle: toggle) { ink in
            if StreamFormat.logoKey(option.id) != nil {
                StreamFormatLogo(format: option.id, color: ink, lightInk: (colorScheme == .dark) != selected)
            } else {
                FilterChipText(title: option.label, ink: ink)
            }
        }
    }
}

/// "Show N streams" with Clear beside it (or under it at large text). Clear
/// slides out of a collapsing slot only while a filter is on.
struct StreamFilterActions: View {
    let count: Int
    let active: Bool
    let contentWidth: CGFloat
    let fontScale: Double
    let apply: () -> Void
    let clear: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(HapticsService.self) private var haptics

    private static let ease = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.24)

    var body: some View {
        let layout = StreamLayout.filterActions(contentWidth: Double(contentWidth), fontScale: fontScale)
        let layoutView = layout.inline ? AnyLayout(HStackLayout(spacing: active ? Spacing.s : 0)) : AnyLayout(VStackLayout(spacing: active ? Spacing.s : 0))
        layoutView {
            Button {
                haptics.play(.selection)
                apply()
            } label: {
                Text("Show \(count) stream\(count == 1 ? "" : "s")")
                    .frame(maxWidth: .infinity)
            }
            .pillButton(.action)
            .accessibilityIdentifier("stream-show-results")

            Button {
                haptics.play(.selection)
                withAnimation(reduceMotion ? nil : Self.ease) { clear() }
            } label: {
                Text("Clear")
                    .navigatorFont(TypeRole.notice.face(.semibold))
                    .frame(maxWidth: layout.inline ? nil : .infinity)
            }
            .pillButton(.secondary)
            .frame(width: layout.inline ? (active ? layout.clearWidth : 0) : nil, height: layout.inline ? nil : (active ? nil : 0))
            .opacity(active ? 1 : 0)
            .clipped()
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
            .accessibilityLabel("Clear filters")
            .accessibilityIdentifier("stream-clear-filters")
        }
        .animation(reduceMotion ? nil : Self.ease, value: active)
    }
}
