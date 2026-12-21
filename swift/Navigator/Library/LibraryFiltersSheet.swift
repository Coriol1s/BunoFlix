#if os(iOS)
// the library tab is iphone and ipad only; apple tv browses from home and search.
import NavigatorKit
import SwiftUI

/// The filters sheet: watched state, favorites, genres, decades and age
/// ratings. Each change applies to the grid behind it after a short pause,
/// so there is no Apply step.
struct LibraryFiltersSheet: View {
    let model: LibraryBrowserModel
    /// Closes the iPad drawer, which is not a presented sheet. Nil in a sheet.
    var close: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(HapticsService.self) private var haptics

    var body: some View {
        Group {
            if let close {
                // the ipad drawer: its own header, since a navigation stack
                // inside the tab's stack would hand its buttons to the tab's bar.
                VStack(spacing: 0) {
                    drawerHeader(close: close)
                    form
                        // solid chips on the glass: glass chips sampled the posters
                        // behind the panel, and a red one read as selected.
                        .environment(\.usesLiquidGlass, false)
                        // the list fades out at the panel's bottom edge, not a hard cut.
                        .mask {
                            VStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: Spacing.xxl)
                            }
                        }
                }
            } else {
                NavigationStack {
                    form
                        // solid chips here too: the sheet is the glass layer, and the HIG keeps
                        // liquid glass out of the content inside it.
                        .environment(\.usesLiquidGlass, false)
                        .navigationTitle("Filters")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { clearButton }
                            ToolbarItem(placement: .confirmationAction) {
                                // the live count, so the sheet says what closing will show.
                                // it holds the last count while the next one loads.
                                Button(showLabel) { dismiss() }
                                    .monospacedDigit()
                                    .disabled(shownCount == 0)
                                    .accessibilityIdentifier("library-filters-done")
                            }
                        }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .task { if model.filterOptions == nil { model.loadFilterOptions() } }
        .onChange(of: model.store.total, initial: true) { _, total in
            if let total { lastCount = total }
        }
        .accessibilityIdentifier("library-filters")
    }

    @ViewBuilder private var clearButton: some View {
        if filters.isActive {
            Button("Clear") {
                haptics.play(.selection)
                model.clearFilters()
            }
            .accessibilityLabel("Clear filters")
            .accessibilityIdentifier("library-filters-clear")
        }
    }

    /// The drawer's header, as an iPadOS panel draws one: the title with
    /// the live count under it, Clear while filters are on, and a round
    /// glass close button. Filters apply as they change, so closing needs
    /// no confirm step.
    private func drawerHeader(close: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text("Filters")
                    .navigatorFont(TypeRole.title)
                    .foregroundStyle(Palette.foreground)
                    .accessibilityAddTraits(.isHeader)
                if let shownCount {
                    // the count the page behind shows, so the panel says what each change did.
                    Text(shownCount == 0 ? "No titles" : LibraryGrid.count(shownCount))
                        .navigatorFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Palette.mutedForeground)
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.2), value: shownCount)
                        .accessibilityIdentifier("library-filters-count")
                }
            }
            Spacer(minLength: 0)
            clearButton
                .buttonStyle(.plain)
                .navigatorFont(TypeRole.bodyMedium.face(.semibold))
                .foregroundStyle(Palette.primary)
                .frame(minHeight: ControlMetrics.minHeight)
                .padding(.top, -Self.closeLift)
            Button { close() } label: {
                LucideIcon(.x, size: 20)
            }
            .glassIconButton(compact: true)
            // centered on the title's line, not on the title and count together.
            .padding(.top, -Self.closeLift)
            .accessibilityLabel("Close filters")
            .accessibilityIdentifier("library-filters-done")
        }
        // the close button's glass sits 20 in from the top and trailing edges,
        // the form's side inset, so the corner reads even; its 48-point target
        // is 4 points wider than the glass on each side.
        .padding(.leading, Spacing.xl)
        .padding(.trailing, Spacing.l)
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.m)
    }

    /// How far the close button rises so its 48-point target centers on the
    /// title's 32-point line.
    private static let closeLift = (ControlMetrics.minHeight - 32) / 2

    /// The drawer spaces its groups wider than the sheet: in a tall narrow
    /// panel, 28 between groups against 12 inside one keeps each group
    /// reading as one block.
    private var groupSpacing: CGFloat { close == nil ? Spacing.xl : 28 }
    private var headingSpacing: CGFloat { close == nil ? Spacing.s : Spacing.m }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: groupSpacing) {
                // one of four, so the segmented control Search uses for
                // its result type, not toggling chips.
                VStack(alignment: .leading, spacing: headingSpacing) {
                    heading("Watched")
                    Picker("Watched", selection: Binding(get: { filters.watch }, set: { watch in
                        haptics.play(.selection)
                        update { $0.watch = watch }
                    })) {
                        ForEach(LibraryWatchFilter.allCases, id: \.self) { watch in
                            Text(watch.label)
                                .navigatorFont(.control)
                                .tag(watch)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.large)
                    .frame(minHeight: ControlMetrics.railHeight)
                    .accessibilityIdentifier("library-filter-watch")
                }
                Toggle("Favorites only", isOn: Binding(
                    get: { filters.favoritesOnly },
                    set: { value in
                        haptics.play(value ? .toggleOn : .toggleOff)
                        update { $0.favoritesOnly = value }
                    }
                ))
                .navigatorFont(TypeRole.bodyMedium.face(.semibold))
                .tint(Palette.primary)
                .accessibilityIdentifier("library-filter-favorites")
                options
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.top, Spacing.s)
            .padding(.bottom, Spacing.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var filters: LibraryFilters { model.preferences.filters }

    /// The latest count the store has, kept while a new filter loads.
    @State private var lastCount: Int?

    private var shownCount: Int? { model.store.total ?? lastCount }

    private var showLabel: String {
        guard let count = shownCount else { return "Done" }
        return count == 0 ? "No titles" : "Show \(LibraryGrid.count(count))"
    }

    private func update(_ change: (inout LibraryFilters) -> Void) {
        var next = filters
        change(&next)
        model.setFilters(next)
    }

    @ViewBuilder private var options: some View {
        if let options = model.filterOptions {
            if !options.genres.isEmpty {
                group("Genres") {
                    ForEach(options.genres, id: \.self) { genre in
                        FilterChip(genre, selected: filters.genres.contains(genre),
                                   identifier: "library-filter-genre-\(genre)") {
                            update { $0.toggleGenre(genre) }
                        }
                    }
                }
            }
            if !options.decades.isEmpty {
                group("Decades") {
                    ForEach(options.decades, id: \.self) { decade in
                        let label = LibraryFilterOptions.decadeLabel(decade)
                        FilterChip(label, selected: filters.decades.contains(decade),
                                   identifier: "library-filter-decade-\(decade)") {
                            update { $0.toggleDecade(decade) }
                        }
                    }
                }
            }
            if !options.officialRatings.isEmpty {
                group("Ratings") {
                    ForEach(options.officialRatings, id: \.self) { rating in
                        FilterChip(rating, selected: filters.officialRatings.contains(rating),
                                   identifier: "library-filter-rating-\(rating)") {
                            update { $0.toggleOfficialRating(rating) }
                        }
                    }
                }
            }
        } else if model.filterOptionsFailed {
            VStack(alignment: .leading, spacing: Spacing.m) {
                Text("Could not load genres, decades and ratings.")
                    .navigatorFont(.caption)
                    .foregroundStyle(Palette.mutedForeground)
                Button("Try again") { model.loadFilterOptions() }
                    .navigatorButton(.secondary)
                    .accessibilityIdentifier("library-filters-retry")
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.xxl)
                .accessibilityLabel("Loading filters")
        }
    }

    /// A group as the stream filter pane draws one: its heading, then the
    /// chips flowing onto as many lines as they need.
    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: headingSpacing) {
            heading(title)
            FlowLayout(spacing: Spacing.s) {
                content()
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .navigatorFont(TypeRole.bodyMedium.face(.semibold))
            .foregroundStyle(Palette.foreground)
            .accessibilityAddTraits(.isHeader)
    }
}

// parity: browse.library-grid
/// The filters as a floating Liquid Glass panel from the trailing edge on
/// iPad, in place of the sheet a phone shows. It keeps the grid in view and
/// undimmed beside it, so each change shows in the posters at once, as the
/// player's track drawer keeps the video in view. It floats 8 points in
/// from the screen edges under the tab bar, with corners concentric to the
/// display's, and closes with a tap outside, a swipe toward the edge, or
/// its close button.
struct LibraryFiltersDrawer: View {
    let model: LibraryBrowserModel
    let onClose: () -> Void

    @State private var shown = false
    @State private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let margin: CGFloat = 8
    /// The iPad display corner (about 18 points) plus the 8-point margin, so
    /// the panel's corners run parallel to the screen's.
    static let radius: CGFloat = 26
    /// Wide enough for a line of genre chips, narrow enough that most of
    /// the grid stays in view.
    static func width(for container: CGFloat) -> CGFloat {
        min(400, max(320, (container * 0.3).rounded()))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = Self.width(for: proxy.size.width)
            let slide = width + Self.margin + 24
            let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
            ZStack(alignment: .trailing) {
                // no dimming: the grid behind is the preview of every change.
                // a tap outside still closes the panel, as a popover does.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                    .ignoresSafeArea()
                    .accessibilityHidden(true)

                LibraryFiltersSheet(model: model, close: close)
                    .clipShape(shape)
                    // tinted toward the page color: clear glass let a red poster
                    // behind tint unselected chips until they read as selected.
                    .glassSurface(in: shape, tint: Palette.background.opacity(0.6))
                    // a soft lift off the posters; glass draws no shadow of its own here.
                    .shadow(color: .black.opacity(0.25), radius: 30, y: 10)
                    .frame(width: width)
                    // under the tab bar, which the page's safe area already clears.
                    .padding(.top, Self.margin)
                    .padding(.bottom, Self.margin)
                    .padding(.trailing, Self.margin)
                    // 8 from the screen's bottom edge too, past the home indicator's
                    // safe area, so the corners nest in the display's.
                    .ignoresSafeArea(edges: .bottom)
                    .offset(x: shown ? max(0, drag) : slide)
                    .gesture(swipe(width: width))
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { close() }
            }
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : Self.openSpring) { shown = true }
        }
    }

    /// The player drawer's springs: no bounce, closing faster than opening.
    static let openSpring = Animation.spring(duration: 0.45, bounce: 0)
    static let closeSpring = Animation.spring(duration: 0.3, bounce: 0)

    private func close() {
        guard shown else { return }
        withAnimation(reduceMotion ? nil : Self.closeSpring) {
            shown = false
            drag = 0
        } completion: {
            onClose()
        }
    }

    /// A swipe toward the trailing edge follows the finger and closes past
    /// a third of the width or on a quick flick.
    private func swipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                drag = max(0, value.translation.width)
            }
            .onEnded { value in
                if drag > width / 3 || value.predictedEndTranslation.width > width / 2 {
                    close()
                } else {
                    withAnimation(reduceMotion ? nil : Self.openSpring) { drag = 0 }
                }
            }
    }
}
#endif
